import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../models/off_peak.dart';
import '../../../platform.dart';
import '../../../providers/downloads_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../services/file_actions.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/ext_chip.dart';
import '../../widgets/pill.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/speed_chart.dart';
import '../../widgets/volt_bar.dart';
import '../modals/refresh_modal.dart';
import '../widgets/status_label.dart';

/// One download, in a single narrow column: the desktop's right-hand pane
/// ([pane]) and a phone's download page.
class DetailScreen extends ConsumerWidget {
  const DetailScreen({super.key, required this.itemId, required this.onBack, this.pane = false});

  final String itemId;

  /// Closes the pane, or goes back to the list on a phone.
  final VoidCallback onBack;

  /// In the desktop's right-hand pane: a close button instead of a way back.
  final bool pane;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final notifier = ref.read(downloadsProvider.notifier);
    // live full item; fall back to the list item before the first poll
    final it =
        ref.watch(liveDownloadProvider(itemId)).value ?? ref.watch(downloadItemProvider(itemId));
    final back = pane
        ? null
        : Semantics(
            button: true,
            child: GestureDetector(
              onTap: onBack,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: isTouch(context) ? 13 : 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chevron_left_rounded, size: 18, color: c.mid),
                    Text('All downloads', style: c.text.uiBase(color: c.mid)),
                  ],
                ),
              ),
            ),
          );
    if (it == null) return Align(alignment: Alignment.topLeft, child: back);

    final p = it.progress;
    final active = it.status == DownloadStatus.downloading;
    final failed = it.status == DownloadStatus.error;
    final expired = failed && it.linkExpired;
    final done = it.status == DownloadStatus.completed;
    final eta = it.etaSeconds;
    final avg = it.speedHistory.isEmpty
        ? 0
        : (it.speedHistory.reduce((a, b) => a + b) / it.speedHistory.length).round();
    final meta = [
      ('Source', it.host),
      ('File type', it.isHls ? 'HLS stream' : _kindOf(it.fileType)),
      // its own folder: the download folder may have changed since it was added
      (
        'Folder',
        // a file moved into a picked folder on Android has a content link
        it.path.isNotEmpty && !it.path.startsWith('content://')
            ? File(it.path).parent.path
            : it.folder.isNotEmpty
            ? it.folder
            : '—',
      ),
      if (it.skipped)
        ('Skipped', 'A file with this name was already there')
      else if (it.isHls)
        ('Segments', '${it.segmentDone} / ${it.segmentTotal}')
      else
        ('Connections', '${it.connections} at once'),
      if (it.retryCount > 0) ('Reconnects', '${it.retryCount}'),
      if (it.scheduled) ('Schedule', _offPeakLabel(ref)),
    ];

    // the one thing to do next, as a full-width button
    final Widget? primary = active
        ? SBtn(
            kind: BtnKind.solid,
            icon: Icons.pause_rounded,
            onPressed: () => notifier.pause(it.id),
            child: const Text('Pause'),
          )
        : it.waitingForOffPeak
        ? SBtn(
            kind: BtnKind.primary,
            icon: Icons.play_arrow_rounded,
            onPressed: () => notifier.setScheduled(it.id, false),
            child: const Text('Start now'),
          )
        : expired
        ? SBtn(
            kind: BtnKind.primary,
            icon: Icons.link_rounded,
            onPressed: () => getNewLink(context, it),
            child: const Text('Get a new link'),
          )
        : done
        ? (isDesktop || Platform.isAndroid
              ? SBtn(
                  kind: BtnKind.solid,
                  icon: Icons.open_in_new_rounded,
                  onPressed: () => FileActions.open(it.path, name: it.name),
                  child: const Text('Open'),
                )
              : null)
        : SBtn(
            kind: BtnKind.primary,
            icon: failed ? Icons.refresh_rounded : Icons.play_arrow_rounded,
            onPressed: () => notifier.resume(it.id),
            child: Text(failed ? 'Retry' : 'Resume'),
          );
    final secondary = [
      if (expired)
        SBtn(
          size: BtnSize.sm,
          icon: Icons.refresh_rounded,
          onPressed: () => notifier.resume(it.id),
          child: const Text('Try again'),
        ),
      if (!done && !it.waitingForOffPeak && !expired)
        SBtn(
          size: BtnSize.sm,
          icon: Icons.schedule_rounded,
          onPressed: () => notifier.setScheduled(it.id, !it.scheduled),
          child: Text(it.scheduled ? 'Unschedule' : 'Schedule'),
        ),
      if ((failed && !expired) || it.status == DownloadStatus.paused)
        SBtn(
          size: BtnSize.sm,
          icon: Icons.link_rounded,
          onPressed: () => showRefreshLinkModal(context, it.id),
          child: const Text('Refresh link'),
        ),
      if (done && isDesktop)
        SBtn(
          size: BtnSize.sm,
          icon: Icons.folder_open_rounded,
          onPressed: () => FileActions.showInFolder(it.path),
          child: const Text('Show in folder'),
        ),
      SBtn(
        size: BtnSize.sm,
        icon: Icons.content_copy_rounded,
        onPressed: () {
          Clipboard.setData(ClipboardData(text: it.url));
          ScaffoldMessenger.maybeOf(
            context,
          )?.showSnackBar(const SnackBar(content: Text('Link copied')));
        },
        child: const Text('Copy link'),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (back != null) ...[back, const SizedBox(height: 12)],
        // name and site, with a close button in the pane
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExtChip(name: it.name, type: it.fileType, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    it.name,
                    style: c.text.head(size: 16).copyWith(height: 1.3),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 3),
                  Text(it.host, style: c.text.uiSm(), overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            if (pane)
              SIconBtn(icon: Icons.close_rounded, size: 30, tooltip: 'Close', onPressed: onBack),
          ],
        ),
        const SizedBox(height: 14),
        StatusLabel(item: it),
        const SizedBox(height: 16),
        if (expired) ...[
          _expiredCard(c, it, () => getNewLink(context, it)),
          const SizedBox(height: 14),
        ] else if (failed && it.error != null) ...[
          _errorCard(c, it.error!),
          const SizedBox(height: 14),
        ],

        // progress, size and the figures that go with them
        _card(
          c,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(fmtPct(p), style: c.text.monoLg().copyWith(fontSize: 26)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      it.savingStream
                          ? stateWord(it)
                          : it.isHls && it.segmentTotal > 0
                          ? '${it.segmentDone} of ${it.segmentTotal} parts'
                          : '${fmtBytes(it.downloadedBytes)} of ${fmtBytes(it.totalBytes)}',
                      textAlign: TextAlign.right,
                      style: c.text.monoSm(color: c.mid),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              VoltBar(
                value: p,
                dim: !active,
                height: 6,
                color: failed && !expired ? c.danger : null,
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(child: _stat(c, 'Speed', active ? fmtSpeed(it.speedBps) : '—')),
                  Expanded(child: _stat(c, 'Peak', it.peakBps > 0 ? fmtSpeed(it.peakBps) : '—')),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: _stat(c, 'Time left', active && eta != null ? fmtEta(eta) : '—')),
                  Expanded(child: _stat(c, 'Average', avg > 0 ? fmtSpeed(avg) : '—')),
                ],
              ),
              if (active && it.speedHistory.any((s) => s > 0)) ...[
                const SizedBox(height: 12),
                SizedBox(
                  height: 40,
                  width: double.infinity,
                  child: SpeedChart(data: it.speedHistory, strokeWidth: 1.6),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),

        // each part's progress
        if (!it.isHls && it.segments.isNotEmpty) ...[
          Row(
            children: [
              Expanded(child: Text('Parts', style: c.text.fieldLabel())),
              Text('${it.segments.length}', style: c.text.monoSm(color: c.mid)),
            ],
          ),
          const SizedBox(height: 8),
          _parts(c, it.segments, dim: !active),
          const SizedBox(height: 16),
        ],

        // the details, one per line
        Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.line)),
          ),
          child: Column(children: [for (final (k, v) in meta) _metaRow(c, k, v)]),
        ),
        if (it.checksum != null) ...[const SizedBox(height: 14), _checksum(context, c, it)],

        // what can be done with it
        const SizedBox(height: 18),
        if (primary != null) ...[
          SizedBox(width: double.infinity, child: primary),
          const SizedBox(height: 8),
        ],
        Wrap(spacing: 8, runSpacing: 8, children: secondary),
        const SizedBox(height: 6),
        SBtn(
          kind: BtnKind.danger,
          size: BtnSize.sm,
          icon: Icons.close_rounded,
          onPressed: () {
            notifier.remove(it.id);
            onBack();
          },
          child: const Text('Remove'),
        ),
      ],
    );
  }

  static String _offPeakLabel(WidgetRef ref) {
    final (start, end) = ref.watch(
      settingsProvider.select((s) => (s.offPeakStartMin, s.offPeakEndMin)),
    );
    return 'Off-peak hours, ${fmtClock(start)}–${fmtClock(end)}';
  }

  static Widget _stat(SColors c, String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: c.text.uiSm(color: c.low)),
      const SizedBox(height: 2),
      Text(value, style: c.text.monoBase()),
    ],
  );

  /// One short bar per part, eight to a row.
  static Widget _parts(SColors c, List<SegmentInfo> segments, {required bool dim}) =>
      GridView.count(
        crossAxisCount: 8,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 6,
        crossAxisSpacing: 4,
        childAspectRatio: 5,
        padding: EdgeInsets.zero,
        children: [
          for (final s in segments)
            Align(
              child: VoltBar(value: s.progress, dim: dim, height: 5),
            ),
        ],
      );

  static Widget _errorCard(SColors c, String error) => Container(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
    decoration: BoxDecoration(
      color: c.danger.withValues(alpha: 0.1),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.danger.withValues(alpha: 0.25)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline_rounded, size: 16, color: c.danger),
        const SizedBox(width: 10),
        Expanded(
          child: Text(error, style: c.text.uiBase(color: c.danger).copyWith(fontSize: 13)),
        ),
      ],
    ),
  );

  /// An expired link is a normal thing for download sites, not a fault: say what
  /// happened, that nothing is lost, and the one thing to do.
  static Widget _expiredCard(SColors c, DownloadItem it, VoidCallback onGetLink) => Container(
    padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
    decoration: BoxDecoration(
      color: c.amber.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.amber.withValues(alpha: 0.25)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.link_off_rounded, size: 17, color: c.amber),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                'The download link expired',
                style: c.text.uiBase(weight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'Download sites often give out links that only work for a few hours. '
          'Nothing is lost: get a fresh link from the same page and Shinsoku '
          'carries on from ${fmtPctWhole(it.progress)}.',
          style: c.text.uiBase(color: c.soft).copyWith(fontSize: 13, height: 1.45),
        ),
        if (it.referrer != null) ...[
          const SizedBox(height: 5),
          Text(
            'Get a new link opens that page. Start the download there again, '
            'as you did the first time.',
            style: c.text.uiBase(color: c.soft).copyWith(fontSize: 13, height: 1.45),
          ),
        ],
        const SizedBox(height: 12),
        SBtn(
          kind: BtnKind.primary,
          size: BtnSize.sm,
          icon: Icons.link_rounded,
          onPressed: onGetLink,
          child: const Text('Get a new link'),
        ),
      ],
    ),
  );

  static Widget _checksum(BuildContext context, SColors c, DownloadItem it) {
    final algo = it.checksumAlgo == 'md5' ? 'MD5' : 'SHA-256';
    final verified = it.checksumVerified;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text('Checksum · $algo', style: c.text.fieldLabel())),
            if (verified != null)
              Pill(
                tone: verified ? PillTone.mint : PillTone.danger,
                child: Text(verified ? 'Verified' : 'Mismatch'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                it.checksum!,
                style: c.text.monoSm(color: c.soft),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SIconBtn(
              icon: Icons.content_copy_rounded,
              size: 28,
              tooltip: 'Copy checksum',
              onPressed: () => Clipboard.setData(ClipboardData(text: it.checksum!)),
            ),
          ],
        ),
      ],
    );
  }

  static Widget _card(SColors c, {required Widget child}) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: c.bg1,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
    ),
    child: child,
  );

  static Widget _metaRow(SColors c, String key, String value) => Container(
    padding: const EdgeInsets.symmetric(vertical: 10),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: c.line)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(key, style: c.text.uiSm()),
        const SizedBox(width: 16),
        // long folders wrap rather than run off a narrow pane
        Expanded(
          child: Text(
            value,
            style: c.text.monoSm(color: c.soft),
            textAlign: TextAlign.right,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );

  static String _kindOf(FileType t) => switch (t) {
    FileType.video => 'Video',
    FileType.archive => 'Archive',
    FileType.app => 'Application',
    FileType.audio => 'Audio',
    FileType.image => 'Image',
    FileType.doc => 'Document',
    FileType.iso => 'Disk image',
    _ => 'File',
  };
}
