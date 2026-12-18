import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:iris/models/file.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:path/path.dart' as p;

FileItem _file(String path) => FileItem(name: p.basename(path), uri: path);

// Returns the [q] quantile of the samples in milliseconds.
double _percentileMs(List<int> microseconds, double q) {
  final sorted = [...microseconds]..sort();
  final index = (sorted.length - 1) * q;
  final low = index.floor();
  final high = index.ceil();
  final value = low == high
      ? sorted[low]
      : sorted[low] + (sorted[high] - sorted[low]) * (index - low);
  return value / 1000;
}

void _report(String name, List<int> samples) {
  // ignore: avoid_print
  print('benchmark[$name] '
      'n=${samples.length} '
      'p50=${_percentileMs(samples, 0.50).toStringAsFixed(3)}ms '
      'p95=${_percentileMs(samples, 0.95).toStringAsFixed(3)}ms '
      'p99=${_percentileMs(samples, 0.99).toStringAsFixed(3)}ms '
      'max=${_percentileMs(samples, 1.0).toStringAsFixed(3)}ms');
}

void main() {
  Directory? tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('iris_thumbnail_bench');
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

  group('thumbnail loading benchmark', () {
    test('cache hit latency stays within tens of milliseconds', () async {
      final files = List.generate(
        200,
        (i) => _file(p.join(tempDir!.path, 'file_$i.mp4')),
      );
      for (final file in files) {
        await (await thumbnailCacheFileFor(file))!
            .writeAsBytes(List.filled(64, 0));
      }

      // Warm up the filesystem caches before sampling.
      for (final file in files.take(20)) {
        await getThumbnail(file);
      }

      final samples = <int>[];
      final results = <String?>[];
      for (final file in files) {
        final stopwatch = Stopwatch()..start();
        final result = await getThumbnail(file);
        stopwatch.stop();
        samples.add(stopwatch.elapsedMicroseconds);
        results.add(result);
      }

      _report('list thumbnail cache hit', samples);
      expect(results.every((r) => r != null), isTrue);
      // A hit is a single existence check plus a size check on the local
      // cache directory, CI runners stay well below 50ms even on cold runs.
      expect(
        _percentileMs(samples, 0.99),
        lessThan(50),
        reason: 'p99 cache hit latency must stay below 50ms',
      );
    });

    test('memory cached previews resolve within microseconds', () async {
      final file = _file(p.join(tempDir!.path, 'video.mp4'));

      final cacheFile =
          await previewCacheFileFor(file, Duration.zero);
      await cacheFile.writeAsBytes(List.filled(64, 0));

      // The first request loads from disk and fills the memory cache.
      expect(await getPreviewThumbnail(file, Duration.zero), isNotNull);

      final samples = <int>[];
      for (int i = 0; i < 500; i++) {
        final stopwatch = Stopwatch()..start();
        final result =
            await getPreviewThumbnail(file, const Duration(seconds: 5));
        stopwatch.stop();
        samples.add(stopwatch.elapsedMicroseconds);
        expect(result, isNotNull);
      }

      _report('preview memory cache hit', samples);
      // Repeated drags over the same bucket never touch the disk again.
      expect(_percentileMs(samples, 1.0), lessThan(5));
    });

    test('queue throughput handles a full screen of requests', () async {
      final files = List.generate(
        200,
        (i) => _file(p.join(tempDir!.path, 'gen_$i.mp4')),
      );

      debugThumbnailGenerator = (file) async {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        return 'thumbnail-${file.getID()}.jpg';
      };

      final stopwatch = Stopwatch()..start();
      final results = await Future.wait(files.map(getThumbnail));
      stopwatch.stop();

      debugThumbnailGenerator = null;
      // ignore: avoid_print
      print('benchmark[queue throughput] '
          'items=${files.length} '
          'total=${stopwatch.elapsedMilliseconds}ms '
          'throughput=${(files.length * 1000 / stopwatch.elapsedMilliseconds).toStringAsFixed(1)}items/s');
      expect(results.every((r) => r != null), isTrue);
      // 200 tasks at 1ms each drain in well under 5s on CI runners.
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('duplicate requests merge into a single queue entry', () async {
      final file = _file(p.join(tempDir!.path, 'missing.mp4'));

      final stopwatch = Stopwatch()..start();
      final results = await Future.wait(
        List.generate(50, (_) => getThumbnail(file)),
      );
      stopwatch.stop();

      // ignore: avoid_print
      print('benchmark[duplicate merge] '
          'requests=50 total=${stopwatch.elapsedMilliseconds}ms');
      expect(results.every((r) => r == null), isTrue);
      expect(debugPendingTaskCount, 0);
    });
  });
}
