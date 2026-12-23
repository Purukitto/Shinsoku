import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../models/list_query.dart';
import '../../../platform.dart';
import '../../../providers/downloads_provider.dart';
import '../../../providers/list_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../services/file_actions.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/ext_chip.dart';
import '../../widgets/list_tools.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/s_menu.dart';
import '../../widgets/segmented_control.dart';

/// The Completed table's columns after the name.
const _sizeW = 84.0;
const _whenW = 96.0;
const _avgW = 100.0;
const _sumW = 140.0;
const _actionsW = 96.0;
const _gap = 14.0;

/// The columns a table [width] wide has room for, keeping 240 for the name:
/// the average speed goes first, then the checksum, which moves under the name.
({bool avg, bool sum}) _columns(double width) {
  final name = width - 48 - _sizeW - _whenW - _actionsW - _gap * 3;
  return (avg: name - _avgW - _sumW - _gap * 2 >= 240, sum: name - _sumW - _gap >= 240);
}

/// Finished downloads: a table on desktop (by day when in date order), rows on
/// a phone, or a grid.
class CompletedScreen extends ConsumerStatefulWidget {
  const CompletedScreen({super.key});

  @override
  ConsumerState<CompletedScreen> createState() => _CompletedScreenState();
}

class _CompletedScreenState extends ConsumerState<CompletedScreen> {
  bool _grid = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final all = ref.watch(completedProvider);
    final filter = ref.watch(listFilterProvider);
    final order = ref.watch(settingsProvider.select((s) => s.doneSort));
    final data = sortDone(all.where(filter.showsDone), order);
    final compact = isCompact(context);
    final narrowed = filter.searching || filter.kind != null;
    final bytes = data.fold(0, (a, d) => a + d.totalBytes);
    final checked = data.where((d) => d.checksumVerified == true).length;
    final latest = data.isEmpty
        ? null
        : data.map((d) => d.completedAt).reduce((a, b) => a.isAfter(b) ? a : b);
    final summary = latest == null
        ? 'Nothing here yet'
        : [
            '${fmtBytes(bytes)} in all',
            'the last one finished ${timeAgo(latest)}',
            if (checked > 0) '$checked checked against a checksum',
          ].join(' · ');

    final body = data.isEmpty
        ? SingleChildScrollView(
            child: narrowed
                ? const NoMatches(active: false)
                : Padding(
                    padding: const EdgeInsets.symmetric(vertical: 48),
                    child: Center(
                      child: Text(
                        'Downloads land here when they finish',
                        style: c.text.uiMd(color: c.mid),
                      ),
                    ),
                  ),
          )
        : _grid
        ? _buildGrid(data, compact)
        : compact
        ? _buildRows(data)
        : _buildTable(data, order);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PageHeader(
          title: filter.kind?.label ?? 'Completed',
          count: data.length == all.length ? '${all.length}' : '${data.length} of ${all.length}',
          summary: Text(summary),
          compact: compact,
          actions: [
            SortButton<DoneSort>(
              value: order,
              options: DoneSort.values,
              label: (o) => o.label,
              compact: compact,
              onChanged: ref.read(settingsProvider.notifier).setDoneSort,
            ),
            // the sidebar's Library does this on desktop
            if (compact) KindFilterButton(counts: countKinds(all)),
            SizedBox(width: compact ? 4 : 0),
            SSegmented<bool>(
              value: _grid,
              onChanged: (v) => setState(() => _grid = v),
              options: const [
                SOption(value: false, icon: Icons.format_list_bulleted_rounded),
                SOption(value: true, icon: Icons.grid_view_rounded),
              ],
            ),
          ],
        ),
        if (!compact && !_grid && data.isNotEmpty) const _TableHeader(),
        Expanded(child: body),
      ],
    );
  }

  /// Desktop: the table, with a heading for each day when in date order.
  Widget _buildTable(List<CompletedDownload> data, DoneSort order) {
    final byDay = order == DoneSort.newest || order == DoneSort.oldest;
    final now = DateTime.now();
    final entries = <Object>[];
    String? day;
    for (final d in data) {
      final g = dayGroup(d.completedAt, now);
      if (byDay && g != day) entries.add(g);
      day = g;
      entries.add(d);
    }
    // shading starts again under each day's heading
    final shade = <int>[];
    var row = 0;
    for (final e in entries) {
      if (e is String) row = 0;
      shade.add(e is String ? 0 : row++);
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: entries.length,
      itemBuilder: (_, i) {
        final e = entries[i];
        if (e is String) return _DayHeading(e);
        final d = e as CompletedDownload;
        return _DoneRow(d: d, shaded: shade[i].isOdd, onAct: (a) => _act(a, d));
      },
    );
  }

  /// A phone: one line of name and one of details, then the ⋯.
  Widget _buildRows(List<CompletedDownload> data) {
    final c = context.colors;
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: data.length,
      itemBuilder: (_, i) {
        final d = data[i];
        // tapping a finished file opens it
        return InkWell(
          onTap: d.skipped ? null : () => _act(_Action.open, d),
          child: Container(
            constraints: const BoxConstraints(minHeight: 66),
            padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.line)),
            ),
            child: Row(
              children: [
                ExtChip(name: d.name, type: d.fileType, size: 36),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.name,
                        style: c.text.uiMd(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${d.host} · ${d.skipped ? 'Already there' : fmtBytes(d.totalBytes)} · '
                        '${timeAgo(d.completedAt)}',
                        style: c.text.uiSm(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                _MoreButton(size: 44, d: d, onSelected: (a) => _act(a, d)),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildGrid(List<CompletedDownload> data, bool compact) {
    final c = context.colors;
    return GridView.builder(
      padding: compact
          ? const EdgeInsets.fromLTRB(16, 4, 16, 24)
          : const EdgeInsets.fromLTRB(24, 4, 24, 24),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: compact ? 2 : 3,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: compact ? 1.25 : 1.9,
      ),
      itemCount: data.length,
      itemBuilder: (_, i) {
        final d = data[i];
        return Container(
          decoration: BoxDecoration(
            color: c.bg1,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line),
          ),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  ExtChip(name: d.name, type: d.fileType, size: 40),
                  _MoreButton(size: 30, d: d, onSelected: (a) => _act(a, d)),
                ],
              ),
              const Spacer(),
              Text(
                d.name,
                style: c.text.uiBase(weight: FontWeight.w500),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                '${d.skipped ? 'Already there' : fmtBytes(d.totalBytes)} · ${timeAgo(d.completedAt)}',
                style: c.text.monoSm(color: c.mid),
              ),
            ],
          ),
        );
      },
    );
  }

  void _say(String text) =>
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));

  /// Out of the hidden folder into the default download folder, where the
  /// gallery and other apps see it.
  Future<void> _unhide(CompletedDownload d) async {
    final dir = await ref.read(defaultDownloadDirProvider.future);
    final ok = await ref.read(downloadsProvider.notifier).moveOut(d.id, dir);
    if (mounted) _say(ok ? 'Moved to $dir' : 'Can’t move it: the file is gone');
  }

  void _act(_Action a, CompletedDownload d) {
    switch (a) {
      case _Action.open:
        FileActions.open(d.path, name: d.name).then((ok) {
          if (!ok && mounted) _say('Can’t open it: the file is gone, or no app opens it');
        });
      case _Action.unhide:
        _unhide(d);
      case _Action.showInFolder:
        FileActions.showInFolder(d.path);
      case _Action.copyLink:
        Clipboard.setData(ClipboardData(text: d.url));
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('Link copied')));
      case _Action.downloadAgain:
        ref
            .read(downloadsProvider.notifier)
            .add(url: d.url, connections: ref.read(settingsProvider).maxConnections);
      case _Action.remove:
        ref.read(downloadsProvider.notifier).removeCompleted(d.id);
        ref.invalidate(completedProvider);
    }
  }
}

class _TableHeader extends StatelessWidget {
  const _TableHeader();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = c.text.uiSm(color: c.mid);
    return LayoutBuilder(builder: (context, box) => _row(c, style, _columns(box.maxWidth)));
  }

  Widget _row(SColors c, TextStyle style, ({bool avg, bool sum}) cols) {
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        spacing: _gap,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 42),
              child: Text('Name', style: style),
            ),
          ),
          SizedBox(
            width: _sizeW,
            child: Text('Size', style: style),
          ),
          SizedBox(
            width: _whenW,
            child: Text('Finished', style: style),
          ),
          if (cols.avg)
            SizedBox(
              width: _avgW,
              child: Text('Average', style: style),
            ),
          if (cols.sum)
            SizedBox(
              width: _sumW,
              child: Text('Checksum', style: style),
            ),
          const SizedBox(width: _actionsW),
        ],
      ),
    );
  }
}

class _DayHeading extends StatelessWidget {
  const _DayHeading(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 6),
      child: Text(
        label,
        style: c.text.uiSm(color: c.soft).copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// One finished download as a table row.
class _DoneRow extends StatefulWidget {
  const _DoneRow({required this.d, required this.shaded, required this.onAct});

  final CompletedDownload d;
  final bool shaded;
  final ValueChanged<_Action> onAct;

  @override
  State<_DoneRow> createState() => _DoneRowState();
}

class _DoneRowState extends State<_DoneRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) => _row(context, _columns(box.maxWidth)));

  Widget _row(BuildContext context, ({bool avg, bool sum}) cols) {
    final c = context.colors;
    final d = widget.d;
    final verified = d.checksumVerified;
    final (sumIcon, sumText, sumColor) = verified == true
        ? (Icons.check_rounded, 'Verified', c.mint)
        : verified == false
        ? (Icons.error_outline_rounded, 'Mismatch', c.danger)
        : d.checksum != null
        ? (Icons.tag_rounded, _short(d.checksum!), c.mid)
        : (null, '—', c.low);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        color: _hovered
            ? c.bg2
            : widget.shaded
            ? c.zebra
            : Colors.transparent,
        child: Row(
          spacing: _gap,
          children: [
            Expanded(
              child: Row(
                children: [
                  ExtChip(name: d.name, type: d.fileType),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          d.name,
                          style: c.text.uiBase(weight: FontWeight.w500),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: d.host),
                              if (!cols.sum && sumIcon != null) ...[
                                const TextSpan(text: '  ·  '),
                                TextSpan(
                                  text: sumText,
                                  style: TextStyle(color: sumColor),
                                ),
                              ],
                            ],
                          ),
                          style: c.text.uiSm(color: c.low),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: _sizeW,
              child: Text(fmtBytes(d.totalBytes), style: c.text.monoSm(color: c.soft)),
            ),
            SizedBox(
              width: _whenW,
              child: Text(timeAgo(d.completedAt), style: c.text.uiSm()),
            ),
            if (cols.avg)
              SizedBox(
                width: _avgW,
                child: d.skipped
                    // not downloaded, so no speed
                    ? Text('Already there', style: c.text.uiSm(color: c.low))
                    : Text(fmtSpeed(d.avgSpeedBps), style: c.text.monoSm(color: c.mid)),
              ),
            if (cols.sum)
              SizedBox(
                width: _sumW,
                child: Row(
                  children: [
                    if (sumIcon != null) ...[
                      Icon(sumIcon, size: 13, color: sumColor),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        sumText,
                        style: c.text.monoSm(color: sumColor),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            SizedBox(
              width: _actionsW,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                spacing: 2,
                children: [
                  SIconBtn(
                    icon: Icons.open_in_new_rounded,
                    size: 28,
                    tooltip: 'Open',
                    onPressed: () => widget.onAct(_Action.open),
                  ),
                  SIconBtn(
                    icon: Icons.folder_open_rounded,
                    size: 28,
                    tooltip: 'Show in folder',
                    onPressed: () => widget.onAct(_Action.showInFolder),
                  ),
                  _MoreButton(size: 28, d: d, onSelected: widget.onAct),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The first and last four of a hash: enough to tell two apart.
  static String _short(String h) =>
      h.length > 12 ? '${h.substring(0, 4)}…${h.substring(h.length - 4)}' : h;
}

enum _Action { open, unhide, showInFolder, copyLink, downloadAgain, remove }

/// The ⋯ on a finished download.
class _MoreButton extends ConsumerWidget {
  const _MoreButton({required this.size, required this.onSelected, required this.d});

  final double size;
  final ValueChanged<_Action> onSelected;
  final CompletedDownload d;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SIconBtn(
      icon: Icons.more_horiz_rounded,
      size: size,
      tooltip: 'More',
      onPressed: () => _show(context, ref),
    );
  }

  Future<void> _show(BuildContext context, WidgetRef ref) async {
    final hidden = ref.read(hiddenDirProvider).value;
    final picked = await showSMenu<_Action>(context, [
      // the file itself, where the system can open it
      if (!d.skipped || isDesktop)
        const SMenuItem(_Action.open, 'Open', icon: Icons.open_in_new_rounded),
      if (isDesktop)
        const SMenuItem(_Action.showInFolder, 'Show in folder', icon: Icons.folder_open_rounded),
      if (hidden != null && d.path.startsWith('$hidden/'))
        const SMenuItem(
          _Action.unhide,
          'Move out of the hidden folder',
          icon: Icons.visibility_rounded,
        ),
      const SMenuItem(_Action.copyLink, 'Copy link', icon: Icons.link_rounded),
      const SMenuItem(_Action.downloadAgain, 'Download again', icon: Icons.download_rounded),
      null,
      SMenuItem(
        _Action.remove,
        'Remove from list',
        icon: Icons.remove_circle_outline_rounded,
        color: context.colors.danger,
      ),
    ]);
    if (picked != null) onSelected(picked);
  }
}
