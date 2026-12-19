import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../models/download_item.dart';
import '../../models/format.dart';
import '../../providers/downloads_provider.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../desktop/modals/refresh_modal.dart';
import '../desktop/widgets/status_label.dart';
import '../download_actions.dart';
import '../widgets/ext_chip.dart';
import '../widgets/s_btn.dart';
import '../widgets/volt_bar.dart';

/// A download in the phone list, between hairlines: name and percent, a thin
/// bar, then size and where it stands. Tapping opens its page, which holds the
/// rarer actions; the one button here pauses, resumes or retries. A long press
/// lists every action, as Ctrl K does on desktop.
class MobileDownloadRow extends ConsumerWidget {
  const MobileDownloadRow({super.key, required this.id, required this.onOpen});

  final String id;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    // Watch only this row's item, as the desktop row does.
    final it = ref.watch(downloadItemProvider(id));
    if (it == null) return const SizedBox.shrink();
    final notifier = ref.read(downloadsProvider.notifier);

    final p = it.progress;
    final active = it.status == DownloadStatus.downloading;
    final failed = it.status == DownloadStatus.error;
    final eta = it.etaSeconds;

    final action = switch (it.status) {
      DownloadStatus.downloading => (Icons.pause_rounded, 'Pause', () => notifier.pause(it.id)),
      _ when it.waitingForOffPeak => (
        Icons.play_arrow_rounded,
        'Start now',
        () => notifier.setScheduled(it.id, false),
      ),
      DownloadStatus.paused ||
      DownloadStatus.queued => (Icons.play_arrow_rounded, 'Resume', () => notifier.resume(it.id)),
      DownloadStatus.error when it.linkExpired => (
        Icons.link_rounded,
        'Get a new link',
        () => getNewLink(context, it),
      ),
      DownloadStatus.error => (Icons.refresh_rounded, 'Retry', () => notifier.resume(it.id)),
      DownloadStatus.completed => null,
    };

    final (state, stateTint) = failed && it.linkExpired
        ? ('Link expired — get a new one to carry on', c.amber)
        : failed
        ? (it.error ?? 'Failed', c.danger)
        : active
        ? ('${fmtSpeed(it.speedBps)}${eta != null ? ' · ${fmtEta(eta)}' : ''}', c.mid)
        : it.waitingForWifi
        ? ('Waiting for Wi-Fi', c.amber)
        : it.waitingForOffPeak
        ? ('Waiting for off-peak hours', c.amber)
        : it.status == DownloadStatus.queued
        ? ('Waiting for a free slot', c.amber)
        : (stateWord(it), stateColor(c, it));
    final size = it.isHls && it.segmentTotal > 0
        ? '${it.segmentDone} / ${it.segmentTotal} parts'
        : '${fmtBytes(it.downloadedBytes)} / ${fmtBytes(it.totalBytes)}';

    return GestureDetector(
      onTap: onOpen,
      onLongPress: () => showDownloadActionSheet(context, ref, it),
      behavior: HitTestBehavior.opaque,
      child: Container(
        height: 76,
        padding: const EdgeInsets.only(left: 16, right: 6),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.line)),
        ),
        child: Row(
          children: [
            ExtChip(name: it.name, type: it.fileType, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          it.name,
                          style: c.text.uiMd(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(fmtPct(p), style: c.text.monoSm(color: c.soft)),
                    ],
                  ),
                  const SizedBox(height: 7),
                  VoltBar(
                    value: p,
                    dim: !active,
                    height: 3,
                    color: failed && !it.linkExpired ? c.danger : null,
                  ),
                  const SizedBox(height: 7),
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: size,
                          style: c.text.monoSm(color: c.mid),
                        ),
                        const TextSpan(text: '  ·  '),
                        TextSpan(
                          text: state,
                          style: TextStyle(color: stateTint),
                        ),
                      ],
                    ),
                    style: c.text.uiSm(color: c.low),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (action != null)
              SIconBtn(icon: action.$1, size: 44, tooltip: action.$2, onPressed: action.$3)
            else
              const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}

/// Every action for [it] in a sheet from the bottom of the screen: the phone's
/// Ctrl K.
Future<void> showDownloadActionSheet(BuildContext context, WidgetRef ref, DownloadItem it) async {
  final actions = downloadActions(it, ref);
  final picked = await showModalBottomSheet<DownloadAction>(
    context: context,
    backgroundColor: context.colors.bg1,
    showDragHandle: true,
    builder: (sheet) {
      final c = sheet.colors;
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                it.name,
                style: c.text.uiSm(color: c.low),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            for (final a in actions)
              if (a == null)
                Container(height: 1, margin: const EdgeInsets.symmetric(vertical: 4), color: c.line)
              else
                InkWell(
                  onTap: () => Navigator.pop(sheet, a),
                  child: Container(
                    height: 52,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      children: [
                        Icon(a.icon, size: 20, color: a.danger ? c.danger : c.mid),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            a.label,
                            style: c.text.uiMd(color: a.danger ? c.danger : c.hi),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            const SizedBox(height: 8),
          ],
        ),
      );
    },
  );
  if (picked != null && context.mounted) picked.run(context);
}
