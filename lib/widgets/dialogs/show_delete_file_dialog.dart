import 'package:flutter/material.dart';
import 'package:iris/utils/get_localizations.dart';

Future<bool> showDeleteFileDialog(BuildContext context) async =>
    await showDialog<bool>(
          context: context,
          builder: (BuildContext context) {
            final t = getLocalizations(context);
            return AlertDialog(
              title: Text(t.delete_local_file),
              content: Text(t.delete_file_confirm),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t.cancel),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(t.ok),
                ),
              ],
            );
          },
        ) ??
        false;
