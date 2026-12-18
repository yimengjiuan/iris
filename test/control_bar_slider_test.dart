import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zustand/flutter_zustand.dart';
import 'package:iris/models/file.dart';
import 'package:iris/models/player.dart';
import 'package:iris/pages/player/control_bar/control_bar_slider.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:provider/provider.dart';

void main() {
  tearDown(() {
    debugPreviewGenerator = null;
  });

  testWidgets('dragging only previews and seeks after release',
      (WidgetTester tester) async {
    int seekCalls = 0;
    int pauseCalls = 0;
    int previewCalls = 0;
    Duration? lastSeek;
    debugPreviewGenerator = (file) async {
      previewCalls++;
      return null;
    };
    final player = MediaPlayer(
      isInitializing: false,
      isPlaying: false,
      externalSubtitles: const [],
      position: const Duration(seconds: 10),
      duration: const Duration(seconds: 100),
      buffer: const Duration(seconds: 20),
      width: 0,
      height: 0,
      saveProgress: () async {},
      play: () async {},
      pause: () async {
        pauseCalls++;
      },
      backward: (_) async {},
      forward: (_) async {},
      stepBackward: () async {},
      stepForward: () async {},
      seek: (position) async {
        seekCalls++;
        lastSeek = position;
      },
    );

    await tester.pumpWidget(
      StoreScope(
        child: Provider<MediaPlayer>.value(
          value: player,
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                child: ControlBarSlider(
                  file: FileItem(
                    name: 'video.mp4',
                    uri: r'C:\videos\video.mp4',
                    type: ContentType.video,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final slider = find.byType(Slider);
    expect(slider, findsOneWidget);

    // Hold and move the thumb: the preview frame is requested for the drag
    // position, the player must not seek while the drag is in progress.
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await tester.pump();
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();

    expect(pauseCalls, 1);
    expect(previewCalls, greaterThan(0));
    expect(seekCalls, 0);

    // Releasing the drag performs the seek to the dragged position.
    await gesture.up();
    await tester.pump();
    await tester.pump();

    expect(seekCalls, 1);
    expect(lastSeek, isNotNull);
    expect(lastSeek!.inMilliseconds, greaterThan(10000));
  });
}
