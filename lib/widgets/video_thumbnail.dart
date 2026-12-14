import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:iris/models/file.dart';
import 'package:iris/utils/get_thumbnail.dart';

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
    final path = useState<String?>(null);

    useEffect(() {
      bool disposed = false;
      getThumbnail(file).then((value) {
        if (!disposed && value != null) path.value = value;
      });
      return () => disposed = true;
    }, [file.getID()]);

    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        width: size,
        height: size,
        child: path.value != null
            ? Image.file(
                File(path.value!),
                fit: BoxFit.cover,
                cacheWidth: (size * 2).round(),
                gaplessPlayback: true,
                errorBuilder: (context, error, stackTrace) =>
                    const Icon(Icons.movie_rounded),
              )
            : const Icon(Icons.movie_rounded),
      ),
    );
  }
}
