import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/downloads_provider.dart';
import '../../services/storage_service.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import 's_btn.dart';
import 's_menu.dart';

/// Picks a folder to save in: the system's folder dialog on desktop, Android's
/// folder picker on a phone. Null when nothing was picked.
Future<PickedFolder?> pickSaveFolder({String? startAt, String confirm = 'Save here'}) async {
  if (Platform.isAndroid) {
    try {
      return await AndroidStorage.pickFolder();
    } catch (_) {
      return null;
    }
  }
  final path = await FileSelectorPlatform.instance.getDirectoryPathWithOptions(
    FileDialogOptions(
      initialDirectory: startAt,
      confirmButtonText: confirm,
      canCreateDirectories: true,
    ),
  );
  return path == null || path.isEmpty ? null : PickedFolder(path: path);
}

/// What to show for [folder], a path the engine writes to: the picked
/// folder's own name for a staging folder (and a category subfolder under it).
String shownFolder(String folder, PickedFolder target) {
  if (target.direct && target.label.isEmpty) return folder;
  if (folder == target.path) return target.shown;
  if (folder.startsWith('${target.path}/')) {
    return '${target.shown}${folder.substring(target.path.length)}';
  }
  return folder;
}

/// The folder a download, or several, will be saved in, with **Change** and
/// **Use default**. On Android, Change also offers the hidden folder.
class SaveFolderRow extends ConsumerWidget {
  const SaveFolderRow({super.key, required this.picked, required this.onChanged, this.folder});

  /// The folder picked for these downloads; null for the download folder.
  final PickedFolder? picked;

  final ValueChanged<PickedFolder?> onChanged;

  /// Where the engine says the file lands (a category subfolder, say).
  final String? folder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final target = picked ?? ref.watch(saveTargetProvider).value;
    final shown = target == null ? '' : shownFolder(folder ?? target.path, target);
    return Row(
      children: [
        Icon(
          target?.label == hiddenLabel ? Icons.visibility_off_outlined : Icons.folder_outlined,
          size: 15,
          color: c.low,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            shown.isEmpty ? '…' : shown,
            style: c.text.monoSm(color: c.mid),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (picked != null) ...[
          const SizedBox(width: 6),
          SBtn(
            kind: BtnKind.plain,
            size: BtnSize.sm,
            onPressed: () => onChanged(null),
            child: const Text('Use default'),
          ),
        ],
        const SizedBox(width: 6),
        Builder(
          builder: (anchor) => SBtn(
            size: BtnSize.sm,
            onPressed: () => _change(anchor, ref, target?.path),
            child: const Text('Change'),
          ),
        ),
      ],
    );
  }

  Future<void> _change(BuildContext anchor, WidgetRef ref, String? current) async {
    if (!Platform.isAndroid) {
      final f = await pickSaveFolder(startAt: current);
      if (f != null) onChanged(f);
      return;
    }
    final choice = await showSMenu<String>(anchor, [
      const SMenuItem('pick', 'Pick a folder…', icon: Icons.folder_open_rounded),
      SMenuItem(
        'hidden',
        'Hidden folder',
        icon: Icons.visibility_off_outlined,
        checked: picked?.label == hiddenLabel,
      ),
    ]);
    switch (choice) {
      case 'pick':
        final f = await pickSaveFolder();
        if (f != null) onChanged(f);
      case 'hidden':
        final dir = await ref.read(hiddenDirProvider.future);
        if (dir != null) onChanged(PickedFolder(path: dir, label: hiddenLabel));
    }
  }
}
