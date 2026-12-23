import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/format.dart';
import '../../models/list_query.dart';
import '../../providers/downloads_provider.dart';
import '../../providers/list_provider.dart';
import '../../providers/settings_provider.dart';
import '../../platform.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import 's_btn.dart';
import 's_menu.dart';
import 'speed_chart.dart';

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

Color stateDot(SColors c, ActiveState s) => switch (s) {
  ActiveState.running => c.accentStart,
  ActiveState.waiting => c.amber,
  ActiveState.paused => c.mid,
  ActiveState.failed => c.danger,
};

/// The top of a list or page: its title in the heading font, a count beside
/// it, a summary line under it, and its tools on the right.
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.count,
    this.summary,
    this.actions = const [],
    this.compact = false,
  });

  final String title;
  final String? count;

  /// One line saying where things stand; a widget so a live part can rebuild
  /// on its own.
  final Widget? summary;
  final List<Widget> actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // with large text the title keeps the line, and the tools go below it
    final large = compact && MediaQuery.textScalerOf(context).scale(1) > 1.4;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(text: title),
              if (count != null)
                TextSpan(
                  text: '  $count',
                  style: c.text.head(size: 15, color: c.mid, weight: FontWeight.w500),
                ),
            ],
          ),
          style: c.text.head(size: 21),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        if (summary != null) ...[
          const SizedBox(height: 4),
          DefaultTextStyle(
            style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            child: summary!,
          ),
        ],
      ],
    );
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(16, 16, 8, 10)
          : const EdgeInsets.fromLTRB(24, 20, 24, 14),
      child: actions.isEmpty
          ? text
          : large
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                text,
                Row(mainAxisAlignment: MainAxisAlignment.end, spacing: 4, children: actions),
              ],
            )
          : Row(
              crossAxisAlignment: summary == null
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.end,
              children: [
                Expanded(child: text),
                const SizedBox(width: 12),
                Row(spacing: compact ? 0 : 8, children: actions),
              ],
            ),
    );
  }
}

/// Downloading's header: the state it shows, how many, where they stand, its
/// order, and Pause all and Resume all (in a menu on a phone).
class ActivePageHeader extends ConsumerWidget {
  const ActivePageHeader({super.key, required this.shown, this.compact = false});

  /// Downloads the search and the state leave in the list.
  final int shown;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final total = ref.watch(activeStatsProvider.select((s) => s.total));
    final state = ref.watch(listFilterProvider.select((f) => f.state));
    final bulk = ref.watch(bulkStateProvider);
    final order = ref.watch(settingsProvider.select((s) => s.activeSort));
    final downloads = ref.read(downloadsProvider.notifier);
    // too narrow for three labelled buttons (beside the pane in a small
    // window): the phone's icon and menu
    return LayoutBuilder(
      builder: (context, box) {
        final tight = compact || box.maxWidth < 640;
        final sort = SortButton<ActiveSort>(
          value: order,
          options: ActiveSort.values,
          label: (o) => o.label,
          compact: tight,
          onChanged: ref.read(settingsProvider.notifier).setActiveSort,
        );
        return PageHeader(
          title: state?.label ?? 'Downloading',
          count: shown == total ? '$total' : '$shown of $total',
          summary: const _ActiveSummary(),
          compact: compact,
          actions: tight
              ? [
                  sort,
                  Builder(
                    builder: (anchor) => SIconBtn(
                      icon: Icons.more_horiz_rounded,
                      size: compact ? 44 : 34,
                      tooltip: 'More',
                      onPressed: () async {
                        final picked = await showSMenu<String>(anchor, [
                          SMenuItem(
                            'pause',
                            'Pause all',
                            icon: Icons.pause_rounded,
                            enabled: bulk.canPause,
                          ),
                          SMenuItem(
                            'resume',
                            'Resume all',
                            icon: Icons.play_arrow_rounded,
                            enabled: bulk.canResume,
                          ),
                        ]);
                        if (picked == 'pause') downloads.pauseAll();
                        if (picked == 'resume') downloads.resumeAll();
                      },
                    ),
                  ),
                ]
              : [
                  sort,
                  SBtn(
                    size: BtnSize.sm,
                    icon: Icons.pause_rounded,
                    disabled: !bulk.canPause,
                    onPressed: downloads.pauseAll,
                    child: const Text('Pause all'),
                  ),
                  SBtn(
                    size: BtnSize.sm,
                    icon: Icons.play_arrow_rounded,
                    disabled: !bulk.canResume,
                    onPressed: downloads.resumeAll,
                    child: const Text('Resume all'),
                  ),
                ],
        );
      },
    );
  }
}

/// "4 running at 67.4 MB/s · 1 paused": rebuilds with the speed on its own.
class _ActiveSummary extends ConsumerWidget {
  const _ActiveSummary();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(activeStatsProvider);
    return Text(activeSummary(stats.states, fmtSpeed(stats.speedBps)));
  }
}

/// Total speed in figures, and the last half minute of it as a line: the
/// slim strip above the Downloading list.
class ThroughputStrip extends ConsumerWidget {
  const ThroughputStrip({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final speed = ref.watch(activeStatsProvider.select((s) => s.speedBps));
    final history = ref.watch(globalSpeedHistoryProvider);
    final peak = history.isEmpty ? 0 : history.reduce((a, b) => a > b ? a : b);
    final parts = fmtSpeed(speed).split(' ');
    // the peak note only where it leaves the line room
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 560;
        return Container(
          height: heightFor(context, compact ? 52 : 64, fontSize: 21),
          margin: compact
              ? const EdgeInsets.fromLTRB(16, 6, 16, 6)
              : const EdgeInsets.fromLTRB(24, 0, 24, 14),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: c.bg1,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line),
          ),
          child: Row(
            children: [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 18),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!compact) ...[
                      Text('THROUGHPUT', style: c.text.section()),
                      const SizedBox(height: 3),
                    ],
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: parts.first),
                          if (parts.length > 1)
                            TextSpan(
                              text: ' ${parts.sublist(1).join(' ')}',
                              style: c.text.uiSm(color: c.mid).copyWith(fontSize: 12.5),
                            ),
                        ],
                      ),
                      style: c.text.monoLg().copyWith(fontSize: compact ? 19 : 22),
                    ),
                  ],
                ),
              ),
              Expanded(child: SpeedChart(data: history, strokeWidth: 2)),
              if (!compact && wide)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            const TextSpan(text: 'peak '),
                            TextSpan(
                              text: fmtSpeed(peak),
                              style: c.text.monoSm(color: c.soft),
                            ),
                          ],
                        ),
                        style: c.text.uiSm(),
                      ),
                      const SizedBox(height: 3),
                      Text('last 30 s', style: c.text.uiSm()),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// A phone's stand-in for the sidebar's By state: All, then each state there
/// is, with how many.
class StateChips extends ConsumerWidget {
  const StateChips({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final counts = ref.watch(
      activeStatsProvider.select((s) => [for (final st in ActiveState.values) s.states[st] ?? 0]),
      // a fresh list each time: compare what is in it
    );
    final total = counts.fold(0, (a, n) => a + n);
    final current = ref.watch(listFilterProvider.select((f) => f.state));
    final filter = ref.read(listFilterProvider.notifier);
    Widget chip(ActiveState? s, String label, int n) {
      final on = current == s;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Semantics(
          selected: on,
          button: true,
          child: GestureDetector(
            onTap: () => filter.setState(s),
            behavior: HitTestBehavior.opaque,
            child: Container(
              // drawn 32 high, and answers over the whole strip
              margin: const EdgeInsets.symmetric(vertical: 6),
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                color: on ? c.bg3 : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: on ? c.lineHi : c.line),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (s != null) ...[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(color: stateDot(c, s), shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    label,
                    style: c.text.uiBase(color: on ? c.hi : c.soft).copyWith(fontSize: 12.5),
                  ),
                  const SizedBox(width: 6),
                  Text('$n', style: c.text.monoSm(color: c.mid)),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: heightFor(context, touchTarget),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 0, 10, 0),
        children: [
          chip(null, 'All', total),
          for (final (i, st) in ActiveState.values.indexed)
            if (counts[i] > 0 || current == st) chip(st, st.label, counts[i]),
        ],
      ),
    );
  }
}

/// In place of a list the search, the state or the kind of file left empty.
class NoMatches extends ConsumerWidget {
  const NoMatches({super.key, this.active = true});

  /// The Downloading list (which a state narrows), or Completed (a kind).
  final bool active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final filter = ref.watch(listFilterProvider);
    final notifier = ref.read(listFilterProvider.notifier);
    final query = filter.search.trim();
    final (message, action, clear) = filter.searching
        ? ('Nothing matches “$query”', 'Clear search', notifier.clearSearch)
        : active
        ? (
            'Nothing ${filter.state?.label.toLowerCase() ?? 'here'}',
            'Show every download',
            () => notifier.setState(null),
          )
        : (
            'No ${filter.kind?.label.toLowerCase() ?? 'files'} here',
            'Show every kind',
            () => notifier.setKind(null),
          );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          Icon(Icons.search_off_rounded, size: 28, color: c.low),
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

/// One line of a list: a download's id, or the header a section starts with.
/// [shade] counts rows from the top of their section, for the zebra.
typedef ListLine = ({String? id, ListSection? head, int shade});

/// [ids] with a header line before each of [sections]; just the ids when
/// there are fewer than two, as one header would say nothing new.
List<ListLine> linesOf(List<String> ids, List<ListSection> sections) {
  final heads = {
    if (sections.length > 1)
      for (final s in sections) s.start: s,
  };
  final out = <ListLine>[];
  var shade = 0;
  for (var i = 0; i < ids.length; i++) {
    if (heads[i] case final head?) {
      out.add((id: null, head: head, shade: 0));
      shade = 0;
    }
    out.add((id: ids[i], head: null, shade: shade++));
  }
  return out;
}

/// The header over one state's downloads, while a list is sorted by status.
class SectionHead extends StatelessWidget {
  const SectionHead(this.section, {super.key, this.compact = false});

  final ListSection section;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      height: heightFor(context, 30),
      alignment: Alignment.bottomLeft,
      padding: EdgeInsets.fromLTRB(compact ? 16 : 24, 0, 16, 5),
      child: Row(
        children: [
          Text(
            section.state.label,
            style: c.text.uiSm(color: c.mid).copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 8),
          Text('${section.count}', style: c.text.monoSm(color: c.low)),
        ],
      ),
    );
  }
}
