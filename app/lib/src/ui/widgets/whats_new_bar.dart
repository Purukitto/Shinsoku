import 'package:material_ui/material_ui.dart';

/// Said once after an update: the version now running, and the way to its
/// notes in Settings. It closes on its own; the notes stay in Settings.
SnackBar whatsNewBar({required String version, required VoidCallback onOpen, double? width}) =>
    SnackBar(
      width: width,
      duration: const Duration(seconds: 10),
      // a bar with an action would otherwise stay until it's dismissed
      persist: false,
      showCloseIcon: true,
      // on one line on a phone, and two only with large text
      actionOverflowThreshold: 0.6,
      content: Text('Shinsoku is now $version'),
      action: SnackBarAction(label: 'What’s new', onPressed: onOpen),
    );
