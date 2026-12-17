import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:iris/models/file.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:iris/utils/get_localizations.dart';

class VideoThumbnail extends HookWidget {
  const VideoThumbnail({
    super.key,
    required this.file,
    this.size = 48,
  });

  final FileItem file;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = getLocalizations(context);
    final path = useState<String?>(null);
    final failed = useState(false);
    final imageFailed = useState(false);
    final attempt = useState(0);

    useEffect(() {
      bool disposed = false;
      bool retried = false;
      failed.value = false;
      imageFailed.value = false;

      void request() {
        getThumbnail(file).then((value) {
          if (disposed) return;
          if (value != null) {
            path.value = value;
            return;
          }
          failed.value = true;
          // Retry automatically once in case of a transient failure,
          // further retries are available by tapping.
          if (retried) return;
          retried = true;
          Future.delayed(const Duration(seconds: 5), () {
            if (!disposed) request();
          });
        });
      }

      request();
      return () => disposed = true;
    }, [file.getID(), attempt.value]);

    Future<void> retry() async {
      // Clear the invalid cached thumbnail so it is generated again.
      if (imageFailed.value) {
        imageFailed.value = false;
        path.value = null;
        await deleteThumbnail(file.uri);
      }
      attempt.value++;
    }

    Widget child;
    if (path.value != null) {
      child = Image.file(
        File(path.value!),
        fit: BoxFit.cover,
        cacheWidth: (size * 2).round(),
        gaplessPlayback: true,
        errorBuilder: (context, error, stackTrace) {
          if (!imageFailed.value) imageFailed.value = true;
          return Icon(
            Icons.error_outline_rounded,
            size: size / 2,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          );
        },
      );
    } else if (failed.value) {
      child = Tooltip(
        message: t.retry,
        child: Icon(
          Icons.error_outline_rounded,
          size: size / 2,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    } else {
      // Loading hint while the thumbnail is being generated.
      child = SizedBox(
        width: size / 3,
        height: size / 3,
        child: const CircularProgressIndicator(strokeWidth: 2),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: GestureDetector(
        onTap: failed.value || imageFailed.value ? retry : null,
        child: SizedBox(
          width: size,
          height: size,
          child: child,
        ),
      ),
    );
  }
}
