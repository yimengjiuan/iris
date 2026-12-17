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

// Generation must stay within this budget so items scrolled into view show
// their thumbnail within a few seconds.
const Duration _waitMetadataTimeout = Duration(seconds: 3);
const Duration _waitFrameTimeout = Duration(seconds: 2);

// Pending thumbnail generation tasks, served in LIFO order so the most
// recently requested (usually the most visible) items are generated first.
class _PendingTask {
  _PendingTask(this.file, this.completer);

  final FileItem file;
  final Completer<String?> completer;
}

final List<_PendingTask> _pending = <_PendingTask>[];
final Map<String, Completer<String?>> _pendingTasks =
    <String, Completer<String?>>{};
bool _draining = false;

// Shared hidden player with an offscreen video output, kept alive to avoid
// recreating a mpv instance (and its render context) for every thumbnail.
Player? _player;

// Test-only overrides to bypass the player and the default cache directory.
@visibleForTesting
Future<String?> Function(FileItem file)? debugThumbnailGenerator;
@visibleForTesting
String? debugThumbnailDirectory;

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
Future<File?> validThumbnailCacheFile(FileItem file) => _validCacheFile(file);

// Returns the cached thumbnail file if it exists and is valid, oversized
// files are deleted so they get regenerated.
Future<File?> _validCacheFile(FileItem file) async {
  final cacheFile = await _thumbnailCacheFile(file);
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

Future<void> _drain() async {
  if (_draining) return;
  _draining = true;
  try {
    while (_pending.isNotEmpty) {
      final task = _pending.removeLast();
      if (identical(_pendingTasks[task.file.getID()], task.completer)) {
        _pendingTasks.remove(task.file.getID());
      }
      String? result;
      try {
        result = await _generateFor(task.file);
      } catch (e) {
        logger('Error generating thumbnail: ${task.file.uri}: $e');
      }
      task.completer.complete(result);
    }
  } finally {
    _draining = false;
  }
}

Future<String?> _generateFor(FileItem file) async {
  try {
    final cacheFile = await _thumbnailCacheFile(file);
    final validCache = await _validCacheFile(file);
    if (validCache != null) return validCache.path;
    if (!await _generate(file.uri, cacheFile!.path)) {
      // The shared player may be in a degraded state after many open/stop
      // cycles, recreate it so subsequent attempts start fresh.
      await _resetPlayer();
      return null;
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
      // an unready context crashes.
      await platform.setProperty(
        'vf',
        'lavfi=[scale=$thumbnailMaxWidth:-2]',
      );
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

Future<bool> _generate(String path, String cachePath) async {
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
    // Some containers report the duration late or not at all, fall back to
    // a screenshot of the first frame instead of failing.
    if (duration > Duration.zero) {
      // Seek to around 10% of the duration to avoid a black first frame.
      final target = duration > const Duration(seconds: 20)
          ? Duration(milliseconds: duration.inMilliseconds ~/ 10)
          : duration ~/ 2;
      await player.seek(target);
      // Wait for the seek to complete.
      final seekDeadline = DateTime.now().add(_waitFrameTimeout);
      while (player.state.position < target &&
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
