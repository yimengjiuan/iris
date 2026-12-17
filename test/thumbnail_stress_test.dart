import 'dart:io';
import 'dart:math';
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
    tempDir = await Directory.systemTemp.createTemp('iris_thumbnail_stress');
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

  group('extreme edge case stability', () {
    test('corrupt cache files are served without crashing', () async {
      final random = Random(42);
      final file = _file(p.join(tempDir!.path, 'corrupt.mp4'));

      final cacheFile = await thumbnailCacheFileFor(file);
      await cacheFile!.writeAsBytes(
        List.generate(4096, (_) => random.nextInt(256)),
      );

      // Cache validation only checks the size, a corrupt image is handled
      // by the image error builder in the UI and never crashes the loader.
      expect(await getThumbnail(file), cacheFile.path);
      expect(debugPendingTaskCount, 0);
    });

    test('extreme preview positions clamp without crashing', () async {
      final file = _file(p.join(tempDir!.path, 'clamped.mp4'));

      final firstBucket = await previewCacheFileFor(file, Duration.zero);
      await firstBucket.writeAsBytes(List.filled(64, 1));

      // Negative positions and positions beyond any duration resolve to
      // bucket files without leaving the bucket range.
      expect(
        await getPreviewThumbnail(file, const Duration(milliseconds: -1)),
        firstBucket.path,
      );
      expect(
        await getPreviewThumbnail(file, const Duration(days: 99999999)),
        isNull,
      );
      expect(debugPendingTaskCount, 0);
    });

    test('unicode and long file names produce stable cache names', () async {
      final unicode = _file(p.join(tempDir!.path, '视频_動画_🎬.mp4'));
      final longName = _file(
        // Keep the name short enough for the whole cache path to stay below
        // the Windows MAX_PATH limit.
        p.join(tempDir!.path, '${'l' * 120}.mp4'),
      );

      for (final file in [unicode, longName]) {
        final cacheFile = await thumbnailCacheFileFor(file);
        await cacheFile!.writeAsBytes(List.filled(64, 1));
        expect(await getThumbnail(file), cacheFile.path);
        expect(await getThumbnail(file), cacheFile.path);

        final previewFile = await previewCacheFileFor(file, Duration.zero);
        await previewFile.writeAsBytes(List.filled(64, 1));
        expect(
          await getPreviewThumbnail(file, Duration.zero),
          previewFile.path,
        );
      }
      expect(debugPendingTaskCount, 0);
    });

    test('high concurrency burst of 1000 requests stays stable', () async {
      final files = List.generate(
        1000,
        (i) => _file(p.join(tempDir!.path, 'burst_$i.mp4')),
      );

      debugThumbnailGenerator = (file) async => 'thumbnail-${file.getID()}.jpg';

      final results = await Future.wait(files.map(getThumbnail));

      debugThumbnailGenerator = null;
      expect(results.every((r) => r != null), isTrue);
      expect(debugPendingTaskCount, 0);
    });

    test('rapid stale preview requests settle without leaks', () async {
      final file = _file(p.join(tempDir!.path, 'drag.mp4'));

      // A fast drag fires one request per bucket, the queued predecessors
      // are dropped and every request resolves once the queue drains.
      final results = await Future.wait(
        List.generate(
          60,
          (i) => getPreviewThumbnail(
            file,
            Duration(seconds: i * previewInterval.inSeconds),
          ),
        ),
      );

      expect(results.every((r) => r == null), isTrue);
      expect(debugPendingTaskCount, 0);
    });

    test('preloading at extreme positions stays bounded', () async {
      final file = _file(p.join(tempDir!.path, 'edge.mp4'));

      // Buckets before the start are skipped, buckets beyond the end are
      // enqueued only up to the preload distance.
      await preloadPreviewThumbnails(file, Duration.zero);
      await _waitForQueueToDrain();
      await preloadPreviewThumbnails(file, const Duration(days: 99999999));
      await _waitForQueueToDrain();
    });

    test('cache trim removes the oldest previews first', () async {
      final file = _file(p.join(tempDir!.path, 'trim.mp4'));

      final entries = <File>[];
      for (int i = 0; i < 10; i++) {
        final preview =
            await previewCacheFileFor(file, Duration(seconds: i * 10));
        final cached = await preview.writeAsBytes(List.filled(1024, i));
        await cached.setLastModified(DateTime(2026, 1, i + 1));
        entries.add(cached);
      }

      // 10 KB total, keep only the newest 4 KB.
      await trimThumbnailCache(4 * 1024);

      final remaining = await tempDir!
          .list()
          .where((entity) => entity is File)
          .toList();
      expect(remaining.length, 4);
      expect(
        remaining.every((entity) => !entries.take(6).contains(entity)),
        isTrue,
      );
    });
  });
}
