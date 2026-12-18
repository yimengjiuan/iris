import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_zustand/flutter_zustand.dart';
import 'package:iris/models/file.dart';
import 'package:iris/models/player.dart';
import 'package:iris/store/use_app_store.dart';
import 'package:iris/store/use_player_ui_store.dart';
import 'package:iris/utils/format_duration_to_minutes.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:provider/provider.dart';

class ControlBarSlider extends HookWidget {
  const ControlBarSlider({
    super.key,
    this.showControl,
    this.disabled = false,
    this.color,
    this.file,
  });

  final void Function()? showControl;
  final bool disabled;
  final Color? color;
  final FileItem? file;

  @override
  Widget build(BuildContext context) {
    final autoPlay = useAppStore().select(context, (state) => state.autoPlay);

    final progress = context.select<
        MediaPlayer,
        ({
          Duration position,
          Duration duration,
          Duration buffer,
        })>(
      (player) => (
        position: player.position,
        duration: player.duration,
        buffer: player.buffer,
      ),
    );

    final play = context.read<MediaPlayer>().play;
    final pause = context.read<MediaPlayer>().pause;
    final seek = context.read<MediaPlayer>().seek;

    // Seek bar frame preview, only for local video files where the shared
    // thumbnail player can open the uri.
    final FileItem? previewFile = file;
    final previewEnabled = !disabled &&
        previewFile != null &&
        previewFile.type == ContentType.video &&
        !previewFile.uri.contains('://') &&
        progress.duration > Duration.zero;

    final dragValue = useState<double?>(null);
    final previewPath = useState<String?>(null);
    final requestToken = useRef<int>(0);

    // Requests the preview frame for the current drag position, stale
    // responses from earlier drag positions are ignored so the popup always
    // shows the frame of the latest position.
    Future<void> requestPreview(double value) async {
      final token = ++requestToken.value;
      final path = await getPreviewThumbnail(
        previewFile!,
        Duration(milliseconds: value.toInt()),
      );
      if (requestToken.value != token) return;
      previewPath.value = path;
    }

    final double max = progress.duration.inMilliseconds.toDouble();
    final double positionValue =
        progress.position.inMilliseconds.toDouble().clamp(0.0, max);
    final double bufferValue =
        progress.buffer.inMilliseconds.toDouble().clamp(0.0, max);
    // While dragging the thumb follows the pointer and the player is not
    // seeked until the drag ends, the label shows the dragged position.
    final double sliderValue = dragValue.value ?? positionValue;
    final Duration displayPosition = dragValue.value != null
        ? Duration(milliseconds: dragValue.value!.toInt())
        : progress.position;

    return ExcludeFocus(
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
        child: Row(
          children: [
            Visibility(
              visible: !disabled,
              child: Text(
                formatDurationToMinutes(displayPosition),
                style: TextStyle(color: color, height: 2),
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Center the preview popup on the thumb, clamped so it
                  // stays inside the slider.
                  const popupWidth = 160.0;
                  final double ratio = max > 0
                      ? (dragValue.value ?? 0).clamp(0.0, max) / max
                      : 0.0;
                  final double trackExtent =
                      (constraints.maxWidth - popupWidth)
                          .clamp(0.0, double.infinity);
                  final double previewLeft = previewEnabled &&
                          dragValue.value != null
                      ? (ratio * constraints.maxWidth - popupWidth / 2)
                          .clamp(0.0, trackExtent)
                      : 0.0;

                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: color?.withAlpha(222) ??
                              Theme.of(context).colorScheme.primary,
                          inactiveTrackColor: color?.withAlpha(70) ??
                              Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: 0.25),
                          secondaryActiveTrackColor: color?.withAlpha(120) ??
                              Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: 0.4),
                          thumbColor: color ??
                              Theme.of(context).colorScheme.primary,
                          thumbShape: RoundSliderThumbShape(
                            enabledThumbRadius: disabled ? 0 : 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 12,
                          ),
                          trackHeight: 4,
                          trackShape: const _CustomTrackShape(),
                        ),
                        child: Slider(
                          value: sliderValue,
                          secondaryTrackValue: bufferValue,
                          min: 0,
                          max: max > 0 ? max : 1.0,
                          onChanged: disabled
                              ? null
                              : (value) {
                                  showControl?.call();
                                  // Do not seek the player while dragging:
                                  // the preview popup shows the frame of the
                                  // dragged position and the player jumps to
                                  // it once the thumb is released.
                                  dragValue.value = value;
                                  if (previewEnabled) {
                                    requestPreview(value);
                                  }
                                },
                          onChangeStart: disabled
                              ? null
                              : (value) {
                                  usePlayerUiStore().updateIsSeeking(true);
                                  pause();
                                  dragValue.value = value;
                                  if (previewEnabled) {
                                    previewPath.value = null;
                                    requestPreview(value);
                                    // Preload the buckets around the drag
                                    // start at low priority so the first
                                    // moves of the thumb hit frames that
                                    // are already generated.
                                    preloadPreviewThumbnails(
                                      previewFile!,
                                      Duration(milliseconds: value.toInt()),
                                    );
                                  }
                                },
                          onChangeEnd: disabled
                              ? null
                              : (value) async {
                                  // The thumb keeps the released position
                                  // until the seek is applied, then the
                                  // preview popup is dismissed.
                                  await seek(
                                    Duration(milliseconds: value.toInt()),
                                  );
                                  if (autoPlay) {
                                    play();
                                  }
                                  usePlayerUiStore().updateIsSeeking(false);
                                  dragValue.value = null;
                                  previewPath.value = null;
                                  requestToken.value++;
                                },
                        ),
                      ),
                      if (previewEnabled && dragValue.value != null)
                        Positioned(
                          left: previewLeft,
                          bottom: 24,
                          child: _PreviewPopup(
                            position: Duration(
                              milliseconds: dragValue.value!.toInt(),
                            ),
                            path: previewPath.value,
                            color: color,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            Visibility(
              visible: !disabled,
              child: Text(
                formatDurationToMinutes(progress.duration),
                style: TextStyle(color: color, height: 2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Floating frame preview shown above the thumb while dragging, it displays
// the frame of the nearest preview bucket and the drag position time.
class _PreviewPopup extends StatelessWidget {
  const _PreviewPopup({
    required this.position,
    required this.path,
    this.color,
  });

  final Duration position;
  final String? path;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 160,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 160,
            height: 90,
            child: path == null
                ? const Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : Image.file(
                    File(path!),
                    fit: BoxFit.cover,
                    cacheWidth: 320,
                    gaplessPlayback: true,
                    errorBuilder: (context, error, stackTrace) =>
                        const SizedBox.shrink(),
                  ),
          ),
          Text(
            formatDurationToMinutes(position),
            style: TextStyle(color: color ?? Colors.white, height: 2),
          ),
        ],
      ),
    );
  }
}

class _CustomTrackShape extends RoundedRectSliderTrackShape {
  const _CustomTrackShape();

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    if (sliderTheme.trackHeight == null || sliderTheme.trackHeight! <= 0) {
      return;
    }

    final Rect trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );

    final Radius trackRadius = Radius.circular(trackRect.height / 2);

    final Paint inactivePaint = Paint()
      ..color = sliderTheme.inactiveTrackColor!;
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, trackRadius),
      inactivePaint,
    );

    if (secondaryOffset != null) {
      final Paint secondaryPaint = Paint()
        ..color = sliderTheme.secondaryActiveTrackColor!;
      final Rect secondaryRect = Rect.fromLTRB(
        trackRect.left,
        trackRect.top,
        secondaryOffset.dx,
        trackRect.bottom,
      );
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(secondaryRect, trackRadius),
        secondaryPaint,
      );
    }

    final Paint activePaint = Paint()..color = sliderTheme.activeTrackColor!;
    final Rect activeRect = Rect.fromLTRB(
      trackRect.left,
      trackRect.top,
      thumbCenter.dx,
      trackRect.bottom,
    );
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(activeRect, trackRadius),
      activePaint,
    );
  }
}
