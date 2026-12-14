import 'dart:io';
import 'package:iris/models/file.dart';
import 'package:iris/utils/get_thumbnail.dart';
import 'package:iris/utils/logger.dart';

Future<void> deleteLocalFile(FileItem file) async {
  if (file.uri.contains('://')) return;
  try {
    final video = File(file.uri);
    if (await video.exists()) {
      await video.delete();
    }
    for (final subtitle in file.subtitles) {
      final subtitleFile = File(subtitle.uri);
      if (await subtitleFile.exists()) {
        await subtitleFile.delete();
      }
    }
    await deleteThumbnail(file.uri);
  } catch (e) {
    logger('Error deleting local file: $e');
  }
}
