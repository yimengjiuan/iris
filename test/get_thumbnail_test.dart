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
      final video = File(p.join(tempDir!.path, 'a.mp4'));
      await video.writeAsBytes(List.filled(16, 0));
      final file = _file(video.path);

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!.writeAsBytes(List.filled(64, 1));

      int generated = 0;
      debugThumbnailGenerator = (f) async {
        generated++;
        return null;
      };

      final result = await getThumbnail(file);

      expect(result, cacheFile.path);
      expect(generated, 0);
    });

    test('rejects an oversized cache file and regenerates', () async {
      final video = File(p.join(tempDir!.path, 'b.mp4'));
      await video.writeAsBytes(List.filled(16, 0));
      final file = _file(video.path);

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!.writeAsBytes(List.filled(thumbnailMaxCacheFileSize + 1024, 0));

      int generated = 0;
      debugThumbnailGenerator = (f) async {
        generated++;
        return null;
      };

      final result = await getThumbnail(file);

      expect(result, isNull);
      expect(generated, 1);
      expect(await cacheFile.exists(), isFalse);
    });

    test('clearThumbnailCache removes the cache directory', () async {
      final dir = Directory(await Future.value(debugThumbnailDirectory!));
      final nested = Directory(p.join(dir.path, 'nested'));
      await nested.create(recursive: true);
      await File(p.join(nested.path, 'thumb.jpg')).writeAsBytes([0]);

      await clearThumbnailCache();

      expect(await dir.exists(), isFalse);
    });
  });

  group('loading performance', () {
    test('handles 100 requests without queuing behind disk misses', () async {
      final files = List.generate(
        100,
        (i) => _file(p.join(tempDir!.path, 'missing_$i.mp4')),
      );

      final stopwatch = Stopwatch()..start();
      final results = await Future.wait(files.map(getThumbnail));
      stopwatch.stop();

      expect(results.every((r) => r == null), isTrue);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });
}
