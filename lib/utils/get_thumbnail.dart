import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:iris/models/file.dart';
import 'package:iris/utils/logger.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

// Thumbnails are generated at this width to keep the JPEG files small and
// the screenshot fast, they are displayed at ~48px (2x for high dpi).
const int thumbnailMaxWidth = 320;
// Cached thumbnails larger than this are treated as invalid and regenerated.
const int thumbnailMaxCacheFileSize = 512 * 1024;
// The thumbnail cache is trimmed down to this size when the app exits.
const int thumbnailCacheMaxBytes = 64 * 1024 * 1024;

// Seek bar preview frames are generated once per interval and reused for
// every drag position inside the same bucket, so dragging shows a recent
// frame without seeking the shared player for every pixel of movement.
const Duration previewInterval = Duration(seconds: 10);
// Resolved preview paths are kept in a small LRU cache so repeated drags
// over the same region do not hit the disk again.
const int previewMemoryCacheMaxEntries = 8;
// When a drag starts, the buckets around the drag position are preloaded at
// low priority so moving the thumb shows frames without visible loading.
const int previewPreloadDistance = 3;

// Generation must stay within this budget so items scrolled into view show
// their thumbnail within a few seconds.
const Duration _waitMetadataTimeout = Duration(seconds: 3);
const Duration _waitFrameTimeout = Duration(seconds: 2);

// Pending thumbnail generation tasks, served in LIFO order so the most
// recently requested (usually the most visible) items are generated first.
class _PendingTask {
  _PendingTask(this.file, this.completer, [this.target]);

  final FileItem file;
  final Completer<String?> completer;
  // Preview tasks carry the bucket start to capture, list thumbnails leave
  // it null and seek to 10% of the duration.
  final Duration? target;
}

final List<_PendingTask> _pending = <_PendingTask>[];
final Map<String, Completer<String?>> _pendingTasks =
    <String, Completer<String?>>{};
// LRU cache of resolved preview paths, the oldest entries sit at the start.
final Map<String, String> _previewMemoryCache = <String, String>{};
bool _draining = false;

// Shared hidden player with an offscreen video output, kept alive to avoid
// recreating a mpv instance (and its render context) for every thumbnail.
Player? _player;

// Test-only overrides to bypass the player and the default cache directory.
@visibleForTesting
Future<String?> Function(FileItem file)? debugThumbnailGenerator;
@visibleForTesting
String? debugThumbnailDirectory;
@visibleForTesting
Future<String?> Function(FileItem file)? debugPreviewGenerator;

String _hash(String value) {
  int hash = 0x811c9dc5;
  for (final int byte in value.codeUnits) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16);
}

Future<String> _thumbnailDirPath() async {
  if (debugThumbnailDirectory != null) return debugThumbnailDirectory!;
  return p.join((await getTemporaryDirectory()).path, 'iris_thumbnails');
}

Future<Directory> _thumbnailDir() async {
  final cacheDir = Directory(await _thumbnailDirPath());
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  return cacheDir;
}

@visibleForTesting
Future<void> clearThumbnailCache() async {
  try {
    final cacheDir = Directory(await _thumbnailDirPath());
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  } catch (e) {
    logger('Error clearing thumbnail cache: $e');
  }
}

// Deletes the oldest cached thumbnails until the cache fits into [maxBytes],
// keeping the cache across sessions without it growing unbounded.
@visibleForTesting
Future<void> trimThumbnailCache([int? maxBytes]) async {
  maxBytes ??= thumbnailCacheMaxBytes;
  try {
    final entities = <File>[];
    await for (final entity in (await _thumbnailDir()).list()) {
      if (entity is File) entities.add(entity);
    }
    int totalSize = 0;
    for (final entity in entities) {
      totalSize += await entity.length();
    }
    if (totalSize <= maxBytes) return;
    entities.sort((a, b) =>
        a.lastModifiedSync().compareTo(b.lastModifiedSync()));
    for (final entity in entities) {
      if (totalSize <= maxBytes) break;
      totalSize -= await entity.length();
      await entity.delete();
    }
  } catch (e) {
    logger('Error trimming thumbnail cache: $e');
  }
}

// The cache name is derived from the file uri and its size from [FileItem],
// so a cache hit costs a single check on the local cache directory and works
// at the same speed on external disks.
Future<File?> _thumbnailCacheFile(FileItem file) async {
  return File(p.join(
    await _thumbnailDirPath(),
    '${_hash(file.uri)}-${p.basenameWithoutExtension(file.uri)}'
    '-${file.size}.jpg',
  ));
}

@visibleForTesting
Future<File?> thumbnailCacheFileFor(FileItem file) => _thumbnailCacheFile(file);

@visibleForTesting
Future<File> previewCacheFileFor(FileItem file, Duration target) =>
    _previewCacheFile(file, target);

@visibleForTesting
int get debugPendingTaskCount => _pendingTasks.length;

@visibleForTesting
Future<File?> validThumbnailCacheFile(FileItem file) => _validCacheFile(file);

// Returns the cached thumbnail file if it exists and is valid, oversized
// files are deleted so they get regenerated.
Future<File?> _validCacheFile(FileItem file) async =>
    _validCacheFileAt(await _thumbnailCacheFile(file));

Future<File?> _validCacheFileAt(File? cacheFile) async {
  if (cacheFile == null) return null;
  if (!await cacheFile.exists()) return null;
  if (await cacheFile.length() > thumbnailMaxCacheFileSize) {
    await cacheFile.delete();
    return null;
  }
  return cacheFile;
}

Future<String?> getThumbnail(FileItem file) async {
  final override = debugThumbnailGenerator;
  if (override != null) return override(file);
  if (file.type != ContentType.video || file.uri.contains('://')) {
    return null;
  }
  // Serve cached thumbnails immediately without waiting for the queue.
  try {
    final cacheFile = await _validCacheFile(file);
    if (cacheFile != null) return cacheFile.path;
  } catch (e) {
    logger('Error reading thumbnail cache: $e');
  }
  // Deduplicate and enqueue with LIFO priority, so the most recently
  // requested (usually the most visible) items are generated first.
  // Duplicate requests (e.g. retries) join the pending task instead of
  // being dropped, so they receive the result when it completes.
  final id = file.getID();
  final existing = _pendingTasks[id];
  if (existing != null) return existing.future;
  final completer = Completer<String?>();
  _pendingTasks[id] = completer;
  _pending.add(_PendingTask(file, completer));
  _drain();
  return completer.future;
}

// The preview cache name extends the list thumbnail name with the bucket
// index, so deleting a file (which matches on the uri hash prefix) removes
// its previews too and the cache trim covers them as well.
Future<File> _previewCacheFile(FileItem file, Duration target) async {
  final bucket = target.inMilliseconds ~/ previewInterval.inMilliseconds;
  return File(p.join(
    await _thumbnailDirPath(),
    '${_hash(file.uri)}-preview-${p.basenameWithoutExtension(file.uri)}'
    '-${file.size}-$bucket.jpg',
  ));
}

Duration _previewBucketStart(Duration position) {
  final bucket =
      position.inMilliseconds ~/ previewInterval.inMilliseconds;
  final milliseconds = bucket * previewInterval.inMilliseconds;
  return Duration(milliseconds: milliseconds < 0 ? 0 : milliseconds);
}

void _touchPreviewMemoryCache(String id, String path) {
  _previewMemoryCache.remove(id);
  _previewMemoryCache[id] = path;
  while (_previewMemoryCache.length > previewMemoryCacheMaxEntries) {
    _previewMemoryCache.remove(_previewMemoryCache.keys.first);
  }
}

// Completes the queued preview tasks of [file] except [keepId] with null,
// their results are stale because the drag moved to another bucket.
void _dropStalePreviewTasks(FileItem file, {String? keepId}) {
  for (int i = _pending.length - 1; i >= 0; i--) {
    final task = _pending[i];
    if (task.target == null || task.file.getID() != file.getID()) continue;
    final id = 'preview:${task.file.getID()}:${task.target!.inMilliseconds}';
    if (id == keepId) continue;
    _pending.removeAt(i);
    if (identical(_pendingTasks[id], task.completer)) {
      _pendingTasks.remove(id);
    }
    task.completer.complete(null);
  }
}

// Returns a preview frame near [position] for the seek bar, generated with
// the same shared player as the list thumbnails and served from the memory
// cache, the disk cache or the generation queue.
Future<String?> getPreviewThumbnail(FileItem file, Duration position) async {
  final override = debugPreviewGenerator;
  if (override != null) return override(file);
  if (file.type != ContentType.video || file.uri.contains('://')) {
    return null;
  }
  final target = _previewBucketStart(position);
  final id = 'preview:${file.getID()}:${target.inMilliseconds}';
  // Serve resolved previews from the LRU memory cache without any I/O.
  final memoryPath = _previewMemoryCache.remove(id);
  if (memoryPath != null) {
    _previewMemoryCache[id] = memoryPath;
    return memoryPath;
  }
  // Serve cached frames immediately without waiting for the queue.
  try {
    final cacheFile =
        await _validCacheFileAt(await _previewCacheFile(file, target));
    if (cacheFile != null) {
      _touchPreviewMemoryCache(id, cacheFile.path);
      return cacheFile.path;
    }
  } catch (e) {
    logger('Error reading preview cache: $e');
  }
  // A fast drag requests many buckets in a row, drop the queued preview
  // tasks of the same file so the shared player never seeks back and forth
  // for positions the user already left.
  _dropStalePreviewTasks(file, keepId: id);
  final existing = _pendingTasks[id];
  if (existing != null) return existing.future;
  final completer = Completer<String?>();
  _pendingTasks[id] = completer;
  _pending.add(_PendingTask(file, completer, target));
  _drain();
  return completer.future;
}

// Enqueues the preview buckets around [position] at low priority, so moving
// the thumb over a preloaded region shows frames without visible loading.
// Preload tasks are inserted at the front of the pending list, the LIFO
// drain serves the most recently requested (usually the current drag
// bucket) first.
Future<void> preloadPreviewThumbnails(FileItem file, Duration position) async {
  if (debugPreviewGenerator != null) return;
  if (file.type != ContentType.video || file.uri.contains('://')) return;
  final start = _previewBucketStart(position);
  try {
    // Inserted from near to far, so the nearest buckets end up closest to
    // the end of the pending list and are served first among the preloads.
    for (int distance = 1; distance <= previewPreloadDistance; distance++) {
      for (final int sign in const [-1, 1]) {
        final milliseconds = start.inMilliseconds +
            sign * distance * previewInterval.inMilliseconds;
        if (milliseconds < 0) continue;
        final target = Duration(milliseconds: milliseconds);
        final id = 'preview:${file.getID()}:${target.inMilliseconds}';
        if (_pendingTasks.containsKey(id)) continue;
        final cacheFile =
            await _validCacheFileAt(await _previewCacheFile(file, target));
        if (cacheFile != null) continue;
        final completer = Completer<String?>();
        _pendingTasks[id] = completer;
        _pending.insert(0, _PendingTask(file, completer, target));
      }
    }
  } catch (e) {
    logger('Error preloading previews: $e');
  }
  _drain();
}

Future<void> _drain() async {
  if (_draining) return;
  _draining = true;
  try {
    while (_pending.isNotEmpty) {
      final task = _pending.removeLast();
      final id = task.target == null
          ? task.file.getID()
          : 'preview:${task.file.getID()}:${task.target!.inMilliseconds}';
      if (identical(_pendingTasks[id], task.completer)) {
        _pendingTasks.remove(id);
      }
      String? result;
      try {
        result = await _generateFor(task);
      } catch (e) {
        logger('Error generating thumbnail: ${task.file.uri}: $e');
      }
      task.completer.complete(result);
    }
  } finally {
    _draining = false;
  }
}

Future<String?> _generateFor(_PendingTask task) async {
  try {
    final cacheFile = task.target == null
        ? await _thumbnailCacheFile(task.file)
        : await _previewCacheFile(task.file, task.target!);
    final validCache = await _validCacheFileAt(cacheFile);
    if (validCache != null) return validCache.path;
    if (!await _generate(task.file.uri, cacheFile!.path, task.target)) {
      // The shared player may be in a degraded state after many open/stop
      // cycles, recreate it so subsequent attempts start fresh.
      await _resetPlayer();
      return null;
    }
    if (task.target != null) {
      _touchPreviewMemoryCache(
        'preview:${task.file.getID()}:${task.target!.inMilliseconds}',
        cacheFile.path,
      );
    }
    return cacheFile.path;
  } catch (e) {
    logger('Error generating thumbnail: $e');
    return null;
  }
}

Future<void> deleteThumbnail(String uri) async {
  if (uri.contains('://')) return;
  try {
    final prefix = '${_hash(uri)}-';
    await for (final entity in (await _thumbnailDir()).list()) {
      if (p.basename(entity.path).startsWith(prefix)) {
        await entity.delete();
      }
    }
  } catch (e) {
    logger('Error deleting thumbnail: $e');
  }
}

Future<Player> _sharedPlayer() async {
  if (_player != null) return _player!;
  final player = Player();
  // Attach a [VideoController] so mpv renders frames to an offscreen texture
  // and keeps the current frame available for screenshots. Without it, mpv
  // uses `vo=null` which discards frames and screenshots always fail.
  // Hardware decoding must stay off: `lavfi` requires software frames, mpv
  // crashes when the filter chain receives D3D11 frames from `hwdec=auto`.
  VideoController(
    player,
    configuration: const VideoControllerConfiguration(hwdec: 'no'),
  );
  final platform = player.platform;
  if (platform is NativePlayer) {
    try {
      // Scale the decoded frames down to the thumbnail size, screenshots of
      // small frames are dramatically faster than full 4K ones. The property
      // is set after the player finished initializing, setting it earlier on
      // an unready context crashes. `fast_bilinear` trades a little scaling
      // quality for speed, invisible at thumbnail size.
      await platform.setProperty(
        'vf',
        'lavfi=[scale=$thumbnailMaxWidth:-2:flags=fast_bilinear]',
      );
      // Software decoding tuned for thumbnails instead of playback: skipping
      // the deblocking loop filter and the full decode quality tweaks speeds
      // up generation measurably on large videos, the artifacts are
      // invisible at thumbnail size.
      await platform.setProperty('vd-lavc-fast', 'yes');
      await platform.setProperty('vd-lavc-skiploopfilter', 'all');
      // Thumbnail frames carry no audio, decoding the audio track only adds
      // CPU and memory pressure on the shared player.
      await platform.setProperty('audio', 'no');
      // Seek to the nearest keyframe instead of the exact position: precise
      // seeks decode every frame up to the target, which takes tens of
      // seconds on large videos with software decoding. A keyframe anywhere
      // near the position is good enough for a thumbnail.
      await platform.setProperty('hr-seek', 'no');
    } catch (e) {
      logger('Error setting thumbnail player properties: $e');
    }
  }
  _player = player;
  return player;
}

Future<void> _resetPlayer() async {
  final player = _player;
  _player = null;
  await player?.dispose();
}

Future<bool> _generate(
  String path,
  String cachePath, [
  Duration? target,
]) async {
  Player? player;
  try {
    if (!await File(path).exists()) return false;
    player = await _sharedPlayer();
    final platform = player.platform;
    await player.open(Media(path), play: false);
    // Wait for the media metadata to be loaded.
    final metadataDeadline = DateTime.now().add(_waitMetadataTimeout);
    while (player.state.duration == Duration.zero &&
        DateTime.now().isBefore(metadataDeadline)) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    final duration = player.state.duration;
    // Preview buckets seek to their bucket start directly, list thumbnails
    // seek to around 10% of the duration to avoid a black first frame.
    final seekTarget = target ??
        (duration > Duration.zero
            ? duration > const Duration(seconds: 20)
                ? Duration(milliseconds: duration.inMilliseconds ~/ 10)
                : duration ~/ 2
            : null);
    // Some containers report the duration late or not at all, fall back to
    // a screenshot of the first frame instead of failing.
    if (seekTarget != null) {
      await player.seek(seekTarget);
      // Wait for the seek to complete.
      final seekDeadline = DateTime.now().add(_waitFrameTimeout);
      while (player.state.position < seekTarget &&
          DateTime.now().isBefore(seekDeadline)) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
    } else {
      await Future.delayed(const Duration(milliseconds: 500));
    }
    // Try to take a screenshot a few times, the video frame may not be
    // ready right after the seek. Fall back to the mpv `screenshot-to-file`
    // command when the in-memory screenshot fails.
    for (int i = 0; i < 3; i++) {
      await Future.delayed(
          i == 0 ? const Duration(milliseconds: 100) : const Duration(milliseconds: 300));
      final bytes = await player.screenshot(format: 'image/jpeg');
      if (bytes != null && bytes.isNotEmpty) {
        await File(cachePath).writeAsBytes(bytes, flush: true);
        return true;
      }
      if (platform is NativePlayer) {
        try {
          await platform.command(['screenshot-to-file', cachePath, 'video']);
        } catch (e) {
          logger('Error taking screenshot to file: $e');
        }
        final file = File(cachePath);
        if (await file.exists() && await file.length() > 0) {
          return true;
        }
      }
    }
    return false;
  } catch (e) {
    logger('Error generating thumbnail: $e');
    // The shared player may be in a broken state, recreate it for the next
    // thumbnail.
    await _resetPlayer();
    return false;
  } finally {
    // Unload the media to release the decoder and cache resources.
    try {
      await player?.stop();
    } catch (_) {}
  }
}
