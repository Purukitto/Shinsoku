import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/download_item.dart';
import '../../models/list_query.dart';
import '../../providers/downloads_provider.dart';
import '../../providers/list_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import 's_btn.dart';
import 's_menu.dart';

IconData kindIcon(FileKind k) => switch (k) {
  FileKind.video => Icons.videocam_outlined,
  FileKind.audio => Icons.music_note_outlined,
  FileKind.image => Icons.image_outlined,
  FileKind.doc => Icons.description_outlined,
  FileKind.app => Icons.download_outlined,
  FileKind.archive => Icons.folder_zip_outlined,
  FileKind.other => Icons.insert_drive_file_outlined,
};

/// Picks a list's order from [options]. A labelled button on desktop; on a
/// phone an icon, with the order in its tooltip.
class SortButton<T> extends StatelessWidget {
  const SortButton({
    super.key,
    required this.value,
    required this.options,
    required this.label,
    required this.onChanged,
    this.compact = false,
  });

  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onChanged;
  final bool compact;

  Future<void> _open(BuildContext anchor) async {
    final picked = await showSMenu<T>(anchor, [
      for (final o in options) SMenuItem(o, label(o), checked: o == value),
    ]);
    if (picked != null && picked != value) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) => Builder(
    builder: (anchor) => compact
        ? SIconBtn(
            icon: Icons.swap_vert_rounded,
            size: 34,
            tooltip: 'Sort: ${label(value)}',
            onPressed: () => _open(anchor),
          )
        : SBtn(
            size: BtnSize.sm,
            icon: Icons.swap_vert_rounded,
            onPressed: () => _open(anchor),
            child: Text(label(value)),
          ),
  );
}

/// The phone's stand-in for the sidebar's Library: shows one kind of file.
class KindFilterButton extends ConsumerWidget {
  const KindFilterButton({super.key, required this.counts});

  /// Finished downloads of each kind there is.
  final Map<FileKind, int> counts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final kind = ref.watch(listFilterProvider.select((f) => f.kind));
    return Builder(
      builder: (anchor) => SIconBtn(
        icon: kind == null ? Icons.filter_list_rounded : kindIcon(kind),
        size: 34,
        active: kind != null,
        tooltip: kind == null ? 'Show one kind of file' : 'Showing ${kind.label}',
        onPressed: () async {
          // wrapped, since a dismissed menu gives null too
          final picked = await showSMenu<(FileKind?,)>(anchor, [
            SMenuItem((null,), 'Every kind', checked: kind == null),
            for (final MapEntry(key: k, value: n) in counts.entries)
              SMenuItem((k,), k.label, checked: k == kind, trailing: '$n'),
          ]);
          if (picked != null && context.mounted) {
            ref.read(listFilterProvider.notifier).setKind(picked.$1);
          }
        },
      ),
    );
  }
}

/// Above the Downloading list: how many there are, their order, and Pause all
/// and Resume all.
class ActiveListHeader extends ConsumerWidget {
  const ActiveListHeader({super.key, required this.shown, this.compact = false});

  /// Downloads the search leaves in the list.
  final int shown;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final total = ref.watch(
      downloadsProvider.select((l) => l.where((i) => i.status != DownloadStatus.completed).length),
    );
    final bulk = ref.watch(bulkStateProvider);
    final order = ref.watch(settingsProvider.select((s) => s.activeSort));
    final downloads = ref.read(downloadsProvider.notifier);
    final count = shown == total ? '$total download${total == 1 ? '' : 's'}' : '$shown of $total';

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(
            child: Text(count, style: c.text.monoSm(), overflow: TextOverflow.ellipsis),
          ),
          SortButton<ActiveSort>(
            value: order,
            options: ActiveSort.values,
            label: (o) => o.label,
            compact: compact,
            onChanged: ref.read(settingsProvider.notifier).setActiveSort,
          ),
          SizedBox(width: compact ? 2 : 8),
          if (compact) ...[
            SIconBtn(
              icon: Icons.pause_rounded,
              tooltip: 'Pause all',
              onPressed: bulk.canPause ? downloads.pauseAll : null,
              color: bulk.canPause ? null : c.faint,
            ),
            SIconBtn(
              icon: Icons.play_arrow_rounded,
              tooltip: 'Resume all',
              onPressed: bulk.canResume ? downloads.resumeAll : null,
              color: bulk.canResume ? null : c.faint,
            ),
          ] else ...[
            SBtn(
              size: BtnSize.sm,
              icon: Icons.pause_rounded,
              disabled: !bulk.canPause,
              onPressed: downloads.pauseAll,
              child: const Text('Pause all'),
            ),
            const SizedBox(width: 8),
            SBtn(
              size: BtnSize.sm,
              icon: Icons.play_arrow_rounded,
              disabled: !bulk.canResume,
              onPressed: downloads.resumeAll,
              child: const Text('Resume all'),
            ),
          ],
        ],
      ),
    );
  }
}

/// In place of a list the search or the kind of file left empty.
class NoMatches extends ConsumerWidget {
  const NoMatches({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final filter = ref.watch(listFilterProvider);
    final notifier = ref.read(listFilterProvider.notifier);
    final query = filter.search.trim();
    final (message, action, clear) = filter.searching
        ? ('Nothing matches “$query”', 'Clear search', notifier.clearSearch)
        : (
            'No ${filter.kind?.label.toLowerCase() ?? 'files'} here',
            'Show every kind',
            () {
              notifier.setKind(null);
            },
          );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          Icon(Icons.search_off_rounded, size: 30, color: c.low),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: c.text.uiMd(color: c.mid),
          ),
          const SizedBox(height: 16),
          SBtn(size: BtnSize.sm, onPressed: clear, child: Text(action)),
        ],
      ),
    );
  }
}
