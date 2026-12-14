import 'dart:io';
import 'dart:typed_data';
import 'package:iris/models/file.dart';
import 'package:iris/utils/logger.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const Duration _waitMetadataTimeout = Duration(seconds: 30);
const Duration _waitFrameTimeout = Duration(seconds: 10);

// Serialize thumbnail generation to keep only one temporary player running.
Future<void> _queue = Future.value();

String _hash(String value) {
  int hash = 0x811c9dc5;
  for (final int byte in value.codeUnits) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16);
}

Future<Directory> _thumbnailDir() async {
  final cacheDir = Directory(
      p.join((await getTemporaryDirectory()).path, 'iris_thumbnails'));
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  return cacheDir;
}

Future<String?> getThumbnail(FileItem file) {
  if (file.type != ContentType.video || file.uri.contains('://')) {
    return Future.value(null);
  }
  final result = _queue.then((_) => _getThumbnail(file));
  _queue = result.then<void>((_) {}, onError: (_) {});
  return result;
}

Future<String?> _getThumbnail(FileItem file) async {
  try {
    final video = File(file.uri);
    if (!await video.exists()) return null;
    final stat = await video.stat();
    final cacheFile = File(p.join(
      (await _thumbnailDir()).path,
      '${_hash(file.uri)}-${p.basenameWithoutExtension(file.uri)}'
      '-${stat.size}-${stat.modified.millisecondsSinceEpoch}.jpg',
    ));
    if (await cacheFile.exists()) return cacheFile.path;
    if (!await _generate(file.uri, cacheFile.path)) return null;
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

Future<bool> _generate(String path, String cachePath) async {
  Player? player;
  try {
    player = Player();
    // Attach a [VideoController] so mpv renders frames to an offscreen
    // texture and keeps the current frame available for screenshots.
    // Without it, mpv uses `vo=null` which discards frames and screenshots
    // always fail.
    VideoController(player);
    final platform = player.platform;
    await player.open(Media(path), play: false);
    // Wait for the media metadata to be loaded.
    final metadataDeadline = DateTime.now().add(_waitMetadataTimeout);
    while (player.state.duration == Duration.zero &&
        DateTime.now().isBefore(metadataDeadline)) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    final duration = player.state.duration;
    if (duration == Duration.zero) return false;
    // Seek to around 10% of the duration to avoid a black first frame.
    final target = duration > const Duration(seconds: 20)
        ? Duration(milliseconds: duration.inMilliseconds ~/ 10)
        : duration ~/ 2;
    await player.seek(target);
    // Wait for the seek to complete.
    final seekDeadline = DateTime.now().add(_waitFrameTimeout);
    while (player.state.position < target &&
        DateTime.now().isBefore(seekDeadline)) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    // Try to take a screenshot several times, the video frame may not be
    // ready right after the seek. Fall back to the mpv `screenshot-to-file`
    // command when the in-memory screenshot fails.
    for (int i = 0; i < 3; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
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
    return false;
  } finally {
    await player?.dispose();
  }
}
