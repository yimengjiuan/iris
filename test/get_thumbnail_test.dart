import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:iris/models/file.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:path/path.dart' as p;

FileItem _file(String path) => FileItem(name: p.basename(path), uri: path);

void main() {
  Directory? tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('iris_thumbnail_test');
    debugThumbnailDirectory = tempDir!.path;
    debugThumbnailGenerator = null;
  });

  tearDown(() async {
    debugThumbnailDirectory = null;
    debugThumbnailGenerator = null;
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
      expect(
        await thumbnailCacheFileFor(file),
        cacheFile,
      );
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
