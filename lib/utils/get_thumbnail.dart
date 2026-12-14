import 'dart:io';
import 'dart:typed_data';
import 'package:iris/models/file.dart';
import 'package:iris/utils/logger.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const Duration _waitMetadataTimeout = Duration(seconds: 30);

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
    final bytes = await _generate(file.uri);
    if (bytes == null) return null;
    await cacheFile.writeAsBytes(bytes, flush: true);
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

Future<Uint8List?> _generate(String path) async {
  Player? player;
  try {
    player = Player();
    await player.open(Media(path), play: false);
    final stopwatch = Stopwatch()..start();
    while (player.state.duration == Duration.zero &&
        stopwatch.elapsed < _waitMetadataTimeout) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    if (player.state.duration == Duration.zero) return null;
    final duration = player.state.duration;
    await player.seek(
      duration > const Duration(seconds: 20)
          ? Duration(milliseconds: duration.inMilliseconds ~/ 10)
          : duration ~/ 2,
    );
    await Future.delayed(const Duration(milliseconds: 300));
    return await player.screenshot(format: 'image/jpeg');
  } catch (e) {
    logger('Error generating thumbnail: $e');
    return null;
  } finally {
    await player?.dispose();
  }
}
