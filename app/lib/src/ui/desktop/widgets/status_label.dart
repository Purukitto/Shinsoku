import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../theme/colors.dart';
import '../../widgets/pill.dart';

/// Where a download stands, in words: [stateWord] and [stateColor] for a list's
/// status column, [StatusLabel] for a pill.
String stateWord(DownloadItem it) => switch (it.status) {
  DownloadStatus.downloading when it.savingStream => 'Saving as MP4',
  DownloadStatus.downloading => 'Downloading',
  DownloadStatus.queued when it.networkHeld => 'Wi-Fi only',
  DownloadStatus.queued when it.scheduled => 'Off-peak',
  DownloadStatus.queued => 'Waiting',
  DownloadStatus.paused => 'Paused',
  DownloadStatus.error when it.linkExpired => 'Link expired',
  DownloadStatus.error => 'Failed',
  DownloadStatus.completed => 'Done',
};

/// How much of a download is here, for its row. A stream's size is an estimate
/// until its last part.
String sizeLine(DownloadItem it) {
  final about = it.isHls && it.downloadedBytes < it.totalBytes ? '~' : '';
  return '${fmtBytes(it.downloadedBytes)} / $about${fmtBytes(it.totalBytes)}';
}

Color stateColor(SColors c, DownloadItem it) => switch (it.status) {
  DownloadStatus.downloading => c.hi,
  DownloadStatus.queued => c.amber,
  DownloadStatus.paused => c.soft,
  DownloadStatus.error when it.linkExpired => c.amber,
  DownloadStatus.error => c.danger,
  DownloadStatus.completed => c.mint,
};

class StatusLabel extends StatelessWidget {
  const StatusLabel({super.key, required this.item});
  final DownloadItem item;

  @override
  Widget build(BuildContext context) {
    final tone = switch (item.status) {
      DownloadStatus.downloading => PillTone.volt,
      DownloadStatus.queued => PillTone.amber,
      DownloadStatus.paused => PillTone.defaultTone,
      DownloadStatus.error when item.linkExpired => PillTone.amber,
      DownloadStatus.error => PillTone.danger,
      DownloadStatus.completed => PillTone.mint,
    };
    final word = switch (item.status) {
      DownloadStatus.queued when item.networkHeld => 'Waiting for Wi-Fi',
      DownloadStatus.queued when item.scheduled => 'Waits for off-peak hours',
      DownloadStatus.queued => 'Waiting for a free slot',
      _ => stateWord(item),
    };
    return Pill(tone: tone, dot: true, child: Text(word));
  }
}
