import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../providers/downloads_provider.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/ext_chip.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/s_menu.dart';
import '../../widgets/volt_bar.dart';
import '../modals/refresh_modal.dart';
import 'status_label.dart';

/// The Downloading table's columns after the name, and the gap between them.
const _progressW = 156.0;
const _speedW = 84.0;
const _leftW = 68.0;
const _actionsW = 92.0;
const _gap = 14.0;
const _rowPad = EdgeInsets.symmetric(horizontal: 24);

/// How much of the table fits: every column; the speed and time left moved
/// under the name; or the progress bar under the name too, as beside the
/// right-hand pane in a small window.
enum _Fit { wide, medium, narrow }

_Fit _fitFor(double width) => width >= 760
    ? _Fit.wide
    : width >= 560
    ? _Fit.medium
    : _Fit.narrow;

/// The column names over the Downloading table.
class DownloadTableHeader extends StatelessWidget {
  const DownloadTableHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = c.text.uiSm(color: c.mid);
    return LayoutBuilder(
      builder: (context, box) {
        final fit = _fitFor(box.maxWidth);
        return Container(
          height: 32,
          padding: _rowPad,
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
              if (fit != _Fit.narrow)
                SizedBox(
                  width: _progressW,
                  child: Text('Progress', style: style),
                ),
              if (fit == _Fit.wide) ...[
                SizedBox(
                  width: _speedW,
                  child: Text('Speed', style: style),
                ),
                SizedBox(
                  width: _leftW,
                  child: Text('Time left', style: style),
                ),
              ],
              const SizedBox(width: _actionsW),
            ],
          ),
        );
      },
    );
  }
}

/// One download as a table row: name and site, progress and size, speed or
/// state, time left, and its actions. Every other row is shaded; the
/// selected one is marked.
class DownloadRow extends ConsumerStatefulWidget {
  const DownloadRow({
    super.key,
    required this.id,
    required this.onOpen,
    this.index = 0,
    this.selected = false,
  });

  final String id;
  final VoidCallback onOpen;

  /// Its place in the list, for the shading.
  final int index;
  final bool selected;

  @override
  ConsumerState<DownloadRow> createState() => _DownloadRowState();
}

class _DownloadRowState extends ConsumerState<DownloadRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // Watch only this row's item — rebuilds when its instance changes, which the
    // tick only does for the actually-downloading item.
    final it = ref.watch(downloadItemProvider(widget.id));
    if (it == null) return const SizedBox.shrink();
    final notifier = ref.read(downloadsProvider.notifier);

    final p = it.progress;
    final active = it.status == DownloadStatus.downloading;
    final failed = it.status == DownloadStatus.error;
    final eta = it.etaSeconds;
    final size = it.isHls && it.segmentTotal > 0
        ? '${it.segmentDone} / ${it.segmentTotal} parts'
        : '${fmtBytes(it.downloadedBytes)} / ${fmtBytes(it.totalBytes)}';
    // what goes after the site, when something is wrong or waiting
    final note = failed && it.linkExpired
        ? 'Link expired — get a new one to carry on'
        : failed
        ? it.error ?? 'Failed'
        : it.waitingForOffPeak
        ? 'waiting for off-peak hours'
        : null;
    final noteColor = failed
        ? (it.linkExpired ? c.amber : c.danger)
        : it.waitingForOffPeak
        ? c.amber
        : c.low;

    final bg = widget.selected
        ? c.selected
        : _hovered
        ? c.bg2
        : widget.index.isOdd
        ? c.zebra
        : Colors.transparent;

    Widget bar() =>
        VoltBar(value: p, dim: !active, color: failed && !it.linkExpired ? c.danger : null);
    Widget pct() => SizedBox(
      width: 44,
      child: Text(
        fmtPct(p),
        textAlign: TextAlign.right,
        style: c.text.monoSm(color: c.soft),
      ),
    );

    final actions = SizedBox(
      width: _actionsW,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        spacing: 2,
        children: [
          if (failed) ...[
            SIconBtn(
              icon: Icons.link_rounded,
              size: 28,
              color: it.linkExpired ? c.amber : null,
              onPressed: () =>
                  it.linkExpired ? getNewLink(context, it) : showRefreshLinkModal(context, it.id),
              tooltip: it.linkExpired ? 'Get a new link' : 'Refresh link',
            ),
            SIconBtn(
              icon: Icons.refresh_rounded,
              size: 28,
              onPressed: () => notifier.resume(it.id),
              tooltip: it.linkExpired ? 'Try again' : 'Retry',
            ),
          ] else if (it.waitingForOffPeak)
            SIconBtn(
              icon: Icons.play_arrow_rounded,
              size: 28,
              onPressed: () => notifier.setScheduled(it.id, false),
              tooltip: 'Start now',
            )
          else if (it.status == DownloadStatus.paused)
            SIconBtn(
              icon: Icons.play_arrow_rounded,
              size: 28,
              onPressed: () => notifier.resume(it.id),
              tooltip: 'Resume',
            )
          else
            SIconBtn(
              icon: Icons.pause_rounded,
              size: 28,
              onPressed: () => notifier.pause(it.id),
              tooltip: 'Pause',
            ),
          DownloadMoreButton(item: it),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, box) {
        final fit = _fitFor(box.maxWidth);
        // without the speed column, the speed (or the state) joins the site
        final speedNote = active
            ? '${fmtSpeed(it.speedBps)}${eta != null ? ' · ${fmtEta(eta)} left' : ''}'
            : stateWord(it);
        final sub = note != null
            ? '${it.host}  ·  $note'
            : fit == _Fit.wide
            ? it.host
            : '${it.host}  ·  $speedNote';
        final name = Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              it.name,
              style: c.text.uiBase(weight: FontWeight.w500),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              sub,
              style: c.text.uiSm(color: note != null ? noteColor : c.low),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (fit == _Fit.narrow) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(child: bar()),
                  pct(),
                ],
              ),
            ],
          ],
        );

        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: widget.onOpen,
            behavior: HitTestBehavior.opaque,
            child: Container(
              height: fit == _Fit.narrow ? 68 : 56,
              padding: _rowPad,
              decoration: BoxDecoration(
                color: bg,
                border: widget.selected
                    ? Border(left: BorderSide(color: c.accentStart, width: 2))
                    : null,
              ),
              child: Row(
                spacing: _gap,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        ExtChip(name: it.name, type: it.fileType),
                        const SizedBox(width: 12),
                        Expanded(child: name),
                      ],
                    ),
                  ),
                  if (fit != _Fit.narrow)
                    SizedBox(
                      width: _progressW,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(child: bar()),
                              pct(),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            size,
                            style: c.text.monoSm(color: c.mid).copyWith(fontSize: 11),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  if (fit == _Fit.wide) ...[
                    SizedBox(
                      width: _speedW,
                      child: active
                          ? Text(fmtSpeed(it.speedBps), style: c.text.monoSm(color: c.hi))
                          : Text(
                              stateWord(it),
                              style: c.text.uiSm(color: stateColor(c, it)),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                    SizedBox(
                      width: _leftW,
                      child: Text(
                        active && eta != null ? fmtEta(eta) : '—',
                        style: c.text.monoSm(color: c.mid),
                      ),
                    ),
                  ],
                  actions,
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The ⋯ on an unfinished download: what isn't worth a button of its own.
class DownloadMoreButton extends ConsumerWidget {
  const DownloadMoreButton({super.key, required this.item, this.size = 28});

  final DownloadItem item;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final it = item;
    final notifier = ref.read(downloadsProvider.notifier);
    return Builder(
      builder: (anchor) => SIconBtn(
        icon: Icons.more_horiz_rounded,
        size: size,
        tooltip: 'More',
        onPressed: () async {
          final c = anchor.colors;
          final picked = await showSMenu<String>(anchor, [
            if (it.status == DownloadStatus.paused)
              const SMenuItem('refresh', 'Refresh link', icon: Icons.link_rounded),
            if (!it.linkExpired)
              SMenuItem(
                'schedule',
                it.scheduled ? 'Run as soon as it can' : 'Run in off-peak hours',
                icon: Icons.schedule_rounded,
              ),
            const SMenuItem('copy', 'Copy link', icon: Icons.content_copy_rounded),
            null,
            SMenuItem('remove', 'Remove', icon: Icons.close_rounded, color: c.danger),
          ]);
          if (!anchor.mounted) return;
          switch (picked) {
            case 'refresh':
              showRefreshLinkModal(anchor, it.id);
            case 'schedule':
              notifier.setScheduled(it.id, !it.scheduled);
            case 'copy':
              Clipboard.setData(ClipboardData(text: it.url));
              ScaffoldMessenger.maybeOf(
                anchor,
              )?.showSnackBar(const SnackBar(content: Text('Link copied')));
            case 'remove':
              notifier.remove(it.id);
          }
        },
      ),
    );
  }
}
