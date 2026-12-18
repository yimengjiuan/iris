import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:iris/models/file.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:path/path.dart' as p;

FileItem _file(String path) => FileItem(name: p.basename(path), uri: path);

// Waits until the generation queue drained, preload enqueues tasks without
// awaiting their completion.
Future<void> _waitForQueueToDrain() async {
  for (int i = 0; i < 1000 && debugPendingTaskCount > 0; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(debugPendingTaskCount, 0);
}

void main() {
  Directory? tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('iris_thumbnail_test');
    debugThumbnailDirectory = tempDir!.path;
    debugThumbnailGenerator = null;
    debugPreviewGenerator = null;
  });

  tearDown(() async {
    debugThumbnailDirectory = null;
    debugThumbnailGenerator = null;
    debugPreviewGenerator = null;
    if (await tempDir!.exists()) {
      await tempDir!.delete(recursive: true);
    }
  });

  group('thumbnail cache', () {
    test('serves a valid cache file without generating', () async {
      final file = _file(p.join(tempDir!.path, 'a.mp4'));

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!.writeAsBytes(List.filled(64, 1));

      final result = await getThumbnail(file);

      expect(result, cacheFile.path);
    });

    test('cache validation deletes oversized files', () async {
      final file = _file(p.join(tempDir!.path, 'b.mp4'));

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!
          .writeAsBytes(List.filled(thumbnailMaxCacheFileSize + 1024, 0));

      final result = await validThumbnailCacheFile(file);

      expect(result, isNull);
      expect(await cacheFile.exists(), isFalse);
    });

    test('cache validation keeps files within the size limit', () async {
      final file = _file(p.join(tempDir!.path, 'c.mp4'));

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!.writeAsBytes(List.filled(thumbnailMaxCacheFileSize, 0));

      final result = await validThumbnailCacheFile(file);

      expect(result?.path, cacheFile.path);
      expect(await cacheFile.exists(), isTrue);
    });

    test('missing files resolve to a null result without a player',
        () async {
      final file = _file(p.join(tempDir!.path, 'missing.mp4'));

      final result = await getThumbnail(file);

      expect(result, isNull);
    });

    test('zero-size cache files are served', () async {
      final file = _file(p.join(tempDir!.path, 'empty.mp4'));

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!.writeAsBytes(List.filled(0, 0));

      final result = await getThumbnail(file);

      expect(result, cacheFile.path);
    });

    test('extreme file sizes produce consistent cache names', () async {
      const extremeSize = 9223372036854775807;
      final file = FileItem(
        name: 'huge.mp4',
        uri: p.join(tempDir!.path, 'huge.mp4'),
        size: extremeSize,
      );

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!.writeAsBytes(List.filled(8, 0));

      expect(await getThumbnail(file), cacheFile.path);
      expect((await thumbnailCacheFileFor(file))!.path, cacheFile.path);
    });

    test('concurrent duplicate requests are merged', () async {
      final file = _file(p.join(tempDir!.path, 'missing.mp4'));

      final results = await Future.wait(
        List.generate(10, (_) => getThumbnail(file)),
      );

      expect(results.every((r) => r == null), isTrue);
      expect(
        await Directory(tempDir!.path).list().toList().then(
              (entities) => entities.isEmpty,
            ),
        isTrue,
      );
    });
  });

  group('thumbnail cache trimming', () {
    test('keeps the newest thumbnails within the size limit', () async {
      for (int i = 0; i < 4; i++) {
        final file = await File(p.join(tempDir!.path, 'thumb_$i.jpg'))
            .writeAsBytes(List.filled(1024, i));
        await file.setLastModified(DateTime(2026, 1, i + 1));
      }

      // 4 KB total, keep only the newest 2 KB.
      await trimThumbnailCache(2 * 1024);

      final remaining = await tempDir!
          .list()
          .where((entity) => entity is File)
          .toList();
      expect(remaining.length, 2);
      expect(
        remaining.every((entity) => p.basename(entity.path) != 'thumb_0.jpg'),
        isTrue,
      );
      expect(
        remaining.every((entity) => p.basename(entity.path) != 'thumb_1.jpg'),
        isTrue,
      );
    });
  });

  group('seek bar previews', () {
    test('positions inside the same bucket share one cache file', () async {
      final file = _file(p.join(tempDir!.path, 'a.mp4'));

      final cacheFile =
          await previewCacheFileFor(file, const Duration(seconds: 5));
      await cacheFile.writeAsBytes(List.filled(64, 1));

      final first = await getPreviewThumbnail(file, const Duration(seconds: 5));
      final second =
          await getPreviewThumbnail(file, const Duration(seconds: 9));

      expect(first, cacheFile.path);
      expect(second, cacheFile.path);
    });

    test('negative positions clamp to the first bucket', () async {
      final file = _file(p.join(tempDir!.path, 'b.mp4'));

      final cacheFile =
          await previewCacheFileFor(file, Duration.zero);
      await cacheFile.writeAsBytes(List.filled(64, 1));

      final result =
          await getPreviewThumbnail(file, const Duration(milliseconds: -500));

      expect(result, cacheFile.path);
    });

    test('non-video and remote files resolve to null', () async {
      final audio = FileItem(
        name: 'a.mp3',
        uri: p.join(tempDir!.path, 'a.mp3'),
        type: ContentType.audio,
      );
      final remote = _file('https://example.com/video.mp4');

      expect(await getPreviewThumbnail(audio, Duration.zero), isNull);
      expect(await getPreviewThumbnail(remote, Duration.zero), isNull);
      expect(debugPendingTaskCount, 0);
    });

    test('missing files resolve to null without a player', () async {
      final file = _file(p.join(tempDir!.path, 'missing.mp4'));

      final results = await Future.wait(
        List.generate(
          8,
          (i) => getPreviewThumbnail(
            file,
            Duration(seconds: i * previewInterval.inSeconds),
          ),
        ),
      );

      expect(results.every((r) => r == null), isTrue);
      expect(debugPendingTaskCount, 0);
    });

    test('preloads only the missing buckets around the position', () async {
      final file = _file(p.join(tempDir!.path, 'c.mp4'));

      // Preload the nearest buckets so they are already cached, negative
      // offsets around 10s are clamped away.
      for (final seconds in [-10, 0, 10, 20, 30, 40]) {
        if (seconds < 0) continue;
        final cacheFile =
            await previewCacheFileFor(file, Duration(seconds: seconds));
        await cacheFile.writeAsBytes(List.filled(64, 1));
      }

      // Buckets 0s..40s around 10s are all cached, nothing is enqueued.
      await preloadPreviewThumbnails(file, const Duration(seconds: 10));
      expect(debugPendingTaskCount, 0);

      // Missing buckets are enqueued and drained, the pending map ends up
      // empty because the missing file resolves without a player.
      await preloadPreviewThumbnails(file, const Duration(seconds: 60));
      await _waitForQueueToDrain();
    });

    test('preload skips non-video and remote files', () async {
      final audio = FileItem(
        name: 'a.mp3',
        uri: p.join(tempDir!.path, 'a.mp3'),
        type: ContentType.audio,
      );
      final remote = _file('https://example.com/video.mp4');

      await preloadPreviewThumbnails(audio, Duration.zero);
      await preloadPreviewThumbnails(remote, Duration.zero);
      expect(debugPendingTaskCount, 0);
    });

    test('deleting a file removes its preview cache files too', () async {
      final file = _file(p.join(tempDir!.path, 'd.mp4'));

      final listCache = await thumbnailCacheFileFor(file);
      await listCache!.writeAsBytes(List.filled(64, 1));
      for (final seconds in [0, 10, 20]) {
        final cacheFile =
            await previewCacheFileFor(file, Duration(seconds: seconds));
        await cacheFile.writeAsBytes(List.filled(64, 1));
      }

      await deleteThumbnail(file.uri);

      final remaining =
          await tempDir!.list().where((entity) => entity is File).toList();
      expect(remaining, isEmpty);
    });
  });

  group('thumbnail bmp encoding', () {
    test('writes a bottom-up 24-bit bmp header', () {
      final pixels = Uint8List.fromList([
        0x11, 0x22, 0x33, 0xFF, // top-left: B, G, R, X
        0x44, 0x55, 0x66, 0xFF, // top-right
        0x77, 0x88, 0x99, 0xFF, // bottom-left
        0xAA, 0xBB, 0xCC, 0xFF, // bottom-right
      ]);

      final bmp = thumbnailBmpForTest(pixels, width: 2, height: 2);
      expect(bmp, isNotNull);

      // 2x2 pixels: row size is 8 (6 bytes + 2 padding), data is 16 bytes.
      expect(bmp!.length, 54 + 16);
      expect(bmp[0], 0x42); // B
      expect(bmp[1], 0x4D); // M
      final header = ByteData.view(bmp.buffer);
      expect(header.getUint32(2, Endian.little), 70);
      expect(header.getUint32(10, Endian.little), 54);
      expect(header.getInt32(18, Endian.little), 2);
      expect(header.getInt32(22, Endian.little), 2);
      expect(header.getUint16(26, Endian.little), 1);
      expect(header.getUint16(28, Endian.little), 24);

      // Rows are stored bottom-up, first row starts at the bottom-left.
      expect(bmp.sublist(54, 60), [0x77, 0x88, 0x99, 0xAA, 0xBB, 0xCC]);
      expect(bmp.sublist(60, 62), [0, 0]);
      expect(bmp.sublist(62, 68), [0x11, 0x22, 0x33, 0x44, 0x55, 0x66]);
    });

    test('downscales wide frames to the thumbnail width', () {
      final pixels = Uint8List(640 * 360 * 4);

      final bmp = thumbnailBmpForTest(pixels, width: 640, height: 360);
      expect(bmp, isNotNull);
      final header = ByteData.view(bmp!.buffer);
      expect(header.getInt32(18, Endian.little), thumbnailMaxWidth);
      expect(header.getInt32(22, Endian.little), 180);
      expect(bmp.length, 54 + ((thumbnailMaxWidth * 3 + 3) ~/ 4) * 4 * 180);
    });

    test('swaps dimensions for rotated videos', () {
      final pixels = Uint8List(4 * 2 * 4);

      final bmp = thumbnailBmpForTest(
        pixels,
        width: 4,
        height: 2,
        rotate: 90,
      );
      expect(bmp, isNotNull);
      final header = ByteData.view(bmp!.buffer);
      expect(header.getInt32(18, Endian.little), 2);
      expect(header.getInt32(22, Endian.little), 4);
    });

    test('rejects missing or mismatched frame dimensions', () {
      final pixels = Uint8List(16);

      expect(thumbnailBmpForTest(pixels, width: 0, height: 0), isNull);
      expect(thumbnailBmpForTest(pixels, width: 3, height: 3), isNull);
    });
  });

  group('loading performance', () {
    test('serves 100 cached thumbnails in milliseconds', () async {
      final files = List.generate(
        100,
        (i) => _file(p.join(tempDir!.path, 'file_$i.mp4')),
      );
      for (final file in files) {
        await (await thumbnailCacheFileFor(file))!
            .writeAsBytes(List.filled(64, 0));
      }

      final stopwatch = Stopwatch()..start();
      final results = await Future.wait(files.map(getThumbnail));
      stopwatch.stop();

      expect(results.every((r) => r != null), isTrue);
      // 100 hits on the local cache directory stay well below a second even
      // on CI runners.
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });
}
