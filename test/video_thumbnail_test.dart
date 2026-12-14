import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iris/l10n/app_localizations.dart';
import 'package:iris/models/file.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:iris/widgets/video_thumbnail.dart';

FileItem _file(int index) =>
    FileItem(name: 'file$index.mp4', uri: 'uri$index');

Widget _list(int count) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ListView.builder(
          itemCount: count,
          itemBuilder: (context, index) => ListTile(
            leading: VideoThumbnail(file: _file(index)),
            title: Text('item $index'),
          ),
        ),
      ),
    );

void main() {
  setUp(() {
    debugThumbnailGenerator = null;
  });

  tearDown(() {
    debugThumbnailGenerator = null;
  });

  // The list builder only builds the visible items, so the lazy loading
  // behavior is identical across 100, 500 and 1000+ item scenarios.
  for (final count in [100, 500, 1000]) {
    testWidgets('lazy loads only visible items in a $count-item list',
        (WidgetTester tester) async {
      final jpeg = base64Decode(
          '/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAv/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAAX/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwA/8A8A/9k=');
      final tempFile = File(
          '${Directory.systemTemp.path}/thumbnail_lazy_${DateTime.now().microsecondsSinceEpoch}.jpg');
      await tempFile.writeAsBytes(jpeg);

      int calls = 0;
      debugThumbnailGenerator = (file) async {
        calls++;
        return tempFile.path;
      };

      await tester.pumpWidget(_list(count));
      await tester.pumpAndSettle();

      // Only a small fraction of the items request a thumbnail initially.
      final initialCalls = calls;
      expect(initialCalls, greaterThan(0));
      expect(initialCalls, lessThan(20));

      // Scrolling triggers loading of the newly visible items.
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(calls, greaterThan(initialCalls));

      await tempFile.delete();
    });
  }

  testWidgets('shows loading hint, failed state and retry',
      (WidgetTester tester) async {
    final jpeg = base64Decode(
        '/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAARCAABAAEDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAv/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAAX/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwA/8A8A/9k=');
    final tempFile = File(
        '${Directory.systemTemp.path}/thumbnail_retry_${DateTime.now().microsecondsSinceEpoch}.jpg');
    await tempFile.writeAsBytes(jpeg);

    bool success = false;
    debugThumbnailGenerator = (file) async => success ? tempFile.path : null;

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ListTile(
          leading: VideoThumbnail(file: _file(0)),
          title: const Text('item 0'),
        ),
      ),
    ));

    // Loading hint is shown while the thumbnail is being generated.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // Generation fails, the failed state is shown after the request settles.
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);

    // The automatic retry fires after 5 seconds and fails again.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);

    // Manual retry succeeds, the thumbnail is displayed.
    success = true;
    await tester.tap(find.byIcon(Icons.error_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);

    await tempFile.delete();
  });
}
