import 'package:flutter/material.dart';

import '../services/phone_copy.dart';

bool _offered = false;

/// Android 11+ only lets an app put a folder at the top of internal storage
/// after "All files access" is switched on. Ask once per app start. Without it
/// the folders are still saved, inside Documents.
Future<void> offerMainStorage(BuildContext context) async {
  if (_offered || !await PhoneCopy.canAskForMainStorage()) return;
  if (!context.mounted) return;
  _offered = true;
  final allow = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Show SecureExam folder in main storage?'),
      content: const Text(
          'Switch on "Allow access to manage all files" for Secure Exam on the next screen. '
          'The SecureExam folder will then appear as soon as you open the file manager.\n\n'
          'Without it, the folder stays inside Documents.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('NOT NOW')),
        FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('ALLOW')),
      ],
    ),
  );
  if (allow != true) return;
  final messenger =
      context.mounted ? ScaffoldMessenger.maybeOf(context) : null;
  final path = await PhoneCopy.requestMainStorage();
  messenger?.showSnackBar(SnackBar(
      content: Text(path == null
          ? 'Permission not given. Folders stay inside Documents.'
          : 'Folders are now in $path')));
}
