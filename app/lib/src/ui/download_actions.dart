import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../models/download_item.dart';
import '../platform.dart';
import '../providers/downloads_provider.dart';
import '../providers/toast_provider.dart';
import '../services/file_actions.dart';
import 'desktop/modals/refresh_modal.dart';

/// Something to do to an unfinished download, and the keys that do it.
class DownloadAction {
  const DownloadAction({
    required this.label,
    required this.icon,
    required this.run,
    this.keys,
    this.danger = false,
  });

  final String label;
  final IconData icon;

  /// Its keys on desktop; null when it has none of its own.
  final SingleActivator? keys;

  /// Drawn in the danger colour: it can't be undone.
  final bool danger;

  /// [context] is where to open a dialog or say that it's done.
  final void Function(BuildContext context) run;
}

const enterKey = SingleActivator(LogicalKeyboardKey.enter);

/// What Enter does to [it]: its first action's name.
String mainActionLabel(DownloadItem it) => switch (it) {
  _ when it.status == DownloadStatus.error => it.linkExpired ? 'Get a new link' : 'Retry',
  _ when it.waitingForOffPeak => 'Start now',
  _ when it.status == DownloadStatus.paused => 'Resume',
  _ => 'Pause',
};

/// Everything that can be done to [it]: the main one (Enter) first, then the
/// rest in groups, a null between them.
List<DownloadAction?> downloadActions(DownloadItem it, WidgetRef ref) {
  final downloads = ref.read(downloadsProvider.notifier);
  final toast = ref.read(barToastProvider.notifier);
  final failed = it.status == DownloadStatus.error;
  final label = mainActionLabel(it);
  final main = switch (label) {
    'Get a new link' => DownloadAction(
      label: label,
      icon: Icons.link_rounded,
      keys: enterKey,
      run: (c) => getNewLink(c, it),
    ),
    'Retry' => DownloadAction(
      label: label,
      icon: Icons.refresh_rounded,
      keys: enterKey,
      run: (_) => downloads.resume(it.id),
    ),
    'Start now' => DownloadAction(
      label: label,
      icon: Icons.play_arrow_rounded,
      keys: enterKey,
      run: (_) => downloads.setScheduled(it.id, false),
    ),
    'Resume' => DownloadAction(
      label: label,
      icon: Icons.play_arrow_rounded,
      keys: enterKey,
      run: (_) => downloads.resume(it.id),
    ),
    _ => DownloadAction(
      label: label,
      icon: Icons.pause_rounded,
      keys: enterKey,
      run: (_) => downloads.pause(it.id),
    ),
  };
  return [
    main,
    if (failed && it.linkExpired)
      DownloadAction(
        label: 'Try again',
        icon: Icons.refresh_rounded,
        run: (_) => downloads.resume(it.id),
      ),
    null,
    if (isDesktop)
      DownloadAction(
        label: 'Show in folder',
        icon: Icons.folder_open_rounded,
        keys: const SingleActivator(LogicalKeyboardKey.keyO, control: true, shift: true),
        run: (_) => FileActions.showInFolder(it.path),
      ),
    DownloadAction(
      label: 'Copy link',
      icon: Icons.content_copy_rounded,
      keys: const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true),
      run: (c) {
        Clipboard.setData(ClipboardData(text: it.url));
        tellDone(c, toast, 'Link copied');
      },
    ),
    if (it.status == DownloadStatus.paused || (failed && !it.linkExpired))
      DownloadAction(
        label: 'Refresh link…',
        icon: Icons.link_rounded,
        keys: const SingleActivator(LogicalKeyboardKey.keyR, control: true),
        run: (c) => showRefreshLinkModal(c, it.id),
      ),
    if (!it.linkExpired)
      DownloadAction(
        label: it.scheduled ? 'Run as soon as it can' : 'Run in off-peak hours',
        icon: Icons.schedule_rounded,
        keys: const SingleActivator(LogicalKeyboardKey.keyT, control: true),
        run: (_) => downloads.setScheduled(it.id, !it.scheduled),
      ),
    null,
    DownloadAction(
      label: 'Remove',
      icon: Icons.close_rounded,
      danger: true,
      keys: const SingleActivator(LogicalKeyboardKey.delete, control: true),
      run: (_) => downloads.remove(it.id),
    ),
  ];
}

/// Says [text] in the status bar on desktop, or in a snack bar on a phone,
/// which has no status bar.
void tellDone(BuildContext context, BarToastNotifier toast, String text) {
  if (isDesktop && !isCompact(context)) {
    toast.say(text);
  } else {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }
}
