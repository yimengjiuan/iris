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
// The limit also leaves room for unscaled frames of sources where the scale
// filter is unavailable.
const int thumbnailMaxCacheFileSize = 1024 * 1024;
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
const Duration _waitMetadataTimeout = Duration(milliseconds: 800);
const Duration _waitFrameTimeout = Duration(milliseconds: 600);
const Duration _waitScreenshotTimeout = Duration(milliseconds: 600);

// Two slots own one hidden player each, so two thumbnails are generated in
// parallel and the visible list fills in about half the time of a serial
// player.
const int _generationSlotCount = 2;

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

// A decoding slot with its own hidden player and video output, the output
// stays attached so mpv renders frames and keeps the current frame available
// for screenshots.
class _GenerationSlot {
  _GenerationSlot(this.index);

  final int index;
  Player? player;
  VideoController? controller;
  bool busy = false;
}

final List<_PendingTask> _pending = <_PendingTask>[];
final Map<String, Completer<String?>> _pendingTasks =
    <String, Completer<String?>>{};
// LRU cache of resolved preview paths, the oldest entries sit at the start.
final Map<String, String> _previewMemoryCache = <String, String>{};
final List<_GenerationSlot> _slots = List<_GenerationSlot>.generate(
  _generationSlotCount,
  (index) => _GenerationSlot(index),
);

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
// the same hidden players as the list thumbnails and served from the memory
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
  // tasks of the same file so the hidden players never seek back and forth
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

void _drain() {
  for (final slot in _slots) {
    if (slot.busy || _pending.isEmpty) continue;
    slot.busy = true;
    _drainSlot(slot);
  }
}

Future<void> _drainSlot(_GenerationSlot slot) async {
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
        result = await _generateFor(slot, task);
      } catch (e) {
        logger('Error generating thumbnail: ${task.file.uri}: $e');
      }
      if (!task.completer.isCompleted) {
        task.completer.complete(result);
      }
    }
  } finally {
    slot.busy = false;
  }
}

Future<String?> _generateFor(_GenerationSlot slot, _PendingTask task) async {
  try {
    // A missing source file must not tear down the slot player, it may be
    // serving a valid item of the same list.
    if (!await File(task.file.uri).exists()) return null;
    final cacheFile = task.target == null
        ? await _thumbnailCacheFile(task.file)
        : await _previewCacheFile(task.file, task.target!);
    final validCache = await _validCacheFileAt(cacheFile);
    if (validCache != null) return validCache.path;
    if (!await _generate(slot, task.file.uri, cacheFile!.path, task.target)) {
      // The slot player may be in a degraded state after a failed load,
      // recreate it so subsequent attempts start fresh.
      await _resetSlot(slot);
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

Future<Player> _slotPlayer(_GenerationSlot slot) async {
  if (slot.player != null) return slot.player!;
  final player = Player();
  // Attach a [VideoController] so mpv renders frames to an offscreen video
  // output and keeps the current frame available for screenshots. Without
  // it, mpv uses `vo=null` which discards frames and screenshots always
  // fail. Hardware decoding must stay off: the `vf` scale filter requires
  // software frames, mpv crashes when the filter chain receives D3D11 frames
  // from `hwdec=auto`.
  final controller = VideoController(
    player,
    configuration: const VideoControllerConfiguration(hwdec: 'no'),
  );
  final platform = player.platform;
  if (platform is NativePlayer) {
    // Decode only what a thumbnail needs: no audio track, no demuxer cache
    // (one-shot reads must not write cache files to the system drive),
    // nearest keyframe seeks and the fast software decoder path. The `set`
    // command reaches both properties and options, `hr-seek` & friends are
    // options and cannot be written through `setProperty`. Each setting is
    // applied independently so an unsupported option in one libmpv build
    // does not prevent the remaining ones from being applied.
    await _setPlayerOption(platform, 'aid', 'no');
    await _setPlayerOption(platform, 'cache', 'no');
    await _setPlayerOption(platform, 'cache-on-disk', 'no');
    await _setPlayerOption(platform, 'hr-seek', 'no');
    await _setPlayerOption(platform, 'vd-lavc-fast', 'yes');
    await _setPlayerOption(platform, 'vd-lavc-skiploopfilter', 'all');
    await _setPlayerOption(platform, 'screenshot-jpeg-quality', '80');
    // Scale the decoded frames down to the thumbnail size, screenshots of
    // small frames are dramatically faster than full 4K ones.
    await _applyScaleFilter(platform);
  }
  slot.player = player;
  slot.controller = controller;
  return player;
}

Future<void> _setPlayerOption(
  NativePlayer platform,
  String name,
  String value,
) async {
  try {
    await platform.command(['set', name, value]);
  } catch (e) {
    logger('Error setting thumbnail player option $name: $e');
  }
}

// Scales decoded frames down to the thumbnail width before they reach the
// video output, screenshots of small frames are dramatically faster than
// full 4K ones. Multiple filter spellings are tried because the libmpv
// builds differ in which libavfilter wrappers are available, the first
// filter reported back by mpv wins.
Future<void> _applyScaleFilter(NativePlayer platform) async {
  for (final filter in [
    'scale=$thumbnailMaxWidth:-2:flags=fast_bilinear',
    'lavfi=[scale=$thumbnailMaxWidth:-2:flags=fast_bilinear]',
    'scale=$thumbnailMaxWidth:-2',
  ]) {
    try {
      await platform.command(['set', 'vf', filter]);
      final applied = await platform.getProperty('vf');
      if (applied.contains('scale')) return;
    } catch (e) {
      logger('Error setting thumbnail player filter: $e');
    }
  }
}

Future<void> _resetSlot(_GenerationSlot slot) async {
  final player = slot.player;
  slot.player = null;
  slot.controller = null;
  await player?.dispose();
}

Future<bool> _generate(
  _GenerationSlot slot,
  String path,
  String cachePath, [
  Duration? target,
]) async {
  Player? player;
  try {
    if (!await File(path).exists()) return false;
    player = await _slotPlayer(slot);
    final platform = player.platform;
    await player.open(Media(path), play: false);
    // Wait for the media metadata to be loaded. The budget stays short so a
    // slow or broken file cannot hold the slot; a missing duration falls
    // back to a screenshot of the first frame below.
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
    if (seekTarget != null && seekTarget > Duration.zero) {
      // The explicit `absolute+keyframes` flag is used because `Player.seek`
      // sends a plain `absolute` seek, which mpv treats as an exact seek
      // that decodes every frame up to the target. The position is only
      // waited on until it changes: a keyframe seek stops at the keyframe
      // before the requested position and never reaches the target itself.
      final priorPosition = player.state.position;
      if (platform is NativePlayer) {
        await platform.command([
          'seek',
          (seekTarget.inMilliseconds / 1000).toStringAsFixed(4),
          'absolute+keyframes',
        ]);
      } else {
        await player.seek(seekTarget);
      }
      final seekDeadline = DateTime.now().add(_waitFrameTimeout);
      while (player.state.position == priorPosition &&
          DateTime.now().isBefore(seekDeadline)) {
        await Future.delayed(const Duration(milliseconds: 20));
      }
    }
    // The screenshot is written by mpv itself: `screenshot-to-file` encodes
    // the current frame natively and saves it straight to a file, which
    // avoids the Dart-side screenshot path (slow JPEG encoding in an isolate
    // and unstable while the frame is not actively rendered). The command
    // writes asynchronously on the player thread, so the file is polled.
    final dir = await _thumbnailDir();
    // mpv expands property references in command arguments, so the frame is
    // written to a neutral temporary name and moved into the cache after the
    // write, file names containing `%` or `$` stay safe.
    final screenshotPath = p.join(dir.path, 'gen-${slot.index}.jpg');
    for (int i = 0; i < 3; i++) {
      await Future.delayed(
          i == 0
              ? const Duration(milliseconds: 60)
              : const Duration(milliseconds: 150));
      final shotFile = File(screenshotPath);
      if (await shotFile.exists()) await shotFile.delete();
      if (platform is NativePlayer) {
        try {
          // After a paused seek mpv may not have pushed a frame to the
          // output yet, stepping one frame forces it to decode and show the
          // frame at the new position.
          if (i > 0) {
            await platform.command(['frame-step']);
          }
          await platform.command(['screenshot-to-file', screenshotPath, 'video']);
        } catch (e) {
          logger('Error taking screenshot to file: $e');
        }
      }
      if (await _waitForScreenshotFile(screenshotPath)) {
        final cacheFile = File(cachePath);
        if (await cacheFile.exists()) await cacheFile.delete();
        await shotFile.rename(cacheFile.path);
        return true;
      }
    }
    final shotFile = File(screenshotPath);
    if (await shotFile.exists()) await shotFile.delete();
    return false;
  } catch (e) {
    logger('Error generating thumbnail: $e');
    return false;
  } finally {
    // Unload the media to release the decoder and cache resources.
    try {
      await player?.stop();
    } catch (_) {}
  }
}

// Polls for the screenshot file written asynchronously by mpv, a zero byte
// file counts as a failed write.
Future<bool> _waitForScreenshotFile(String screenshotPath) async {
  final file = File(screenshotPath);
  final deadline = DateTime.now().add(_waitScreenshotTimeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await file.exists() && await file.length() > 0) return true;
    await Future.delayed(const Duration(milliseconds: 20));
  }
  return false;
}
