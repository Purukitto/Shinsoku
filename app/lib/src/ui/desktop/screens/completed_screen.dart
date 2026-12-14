import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../platform.dart';
import '../../../providers/downloads_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../services/file_actions.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/ext_chip.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/segmented_control.dart';
import '../../widgets/pill.dart';

class CompletedScreen extends ConsumerStatefulWidget {
  const CompletedScreen({super.key});

  @override
  ConsumerState<CompletedScreen> createState() => _CompletedScreenState();
}

class _CompletedScreenState extends ConsumerState<CompletedScreen> {
  String _view = 'list';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final data = completedDownloads;
    final totalBytes = data.fold(0, (a, d) => a + d.totalBytes);
    final compact = isCompact(context);

    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(16, 16, 16, 0)
          : const EdgeInsets.fromLTRB(24, 24, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('${data.length} files · ${fmtBytes(totalBytes)} total', style: c.text.monoSm()),
              SSegmented<String>(
                value: _view,
                onChanged: (v) => setState(() => _view = v),
                options: const [
                  SOption(value: 'list', icon: Icons.format_list_bulleted_rounded),
                  SOption(value: 'grid', icon: Icons.grid_view_rounded),
                ],
              ),
            ],
          ),
          const SizedBox(height: 18),
          // lazy list/grid — only viewport items are built
          Expanded(child: _view == 'list' ? _buildList(data, compact) : _buildGrid(data, compact)),
        ],
      ),
    );
  }

  /// On a phone a row keeps the name and details; the speed and the buttons
  /// don't fit beside them.
  Widget _buildList(List<CompletedDownload> data, bool compact) {
    final c = context.colors;
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 40),
      itemCount: data.length,
      itemBuilder: (_, i) {
        final d = data[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Container(
            decoration: BoxDecoration(
              color: c.bg1,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                ExtChip(name: d.name, type: d.fileType, size: 42),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.name,
                        style: c.text.uiMd().copyWith(fontWeight: FontWeight.w500),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${d.host} · ${fmtBytes(d.totalBytes)} · ${timeAgo(d.completedAt)}',
                        style: c.text.monoSm(),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (!compact) ...[
                  Pill(
                    tone: PillTone.mint,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.check_rounded, size: 11),
                        const SizedBox(width: 5),
                        Text('${fmtSpeed(d.avgSpeedBps)} avg'),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  SIconBtn(
                    icon: Icons.open_in_new_rounded,
                    size: 32,
                    tooltip: 'Open',
                    onPressed: () => FileActions.open(d.path),
                  ),
                  SIconBtn(
                    icon: Icons.folder_open_rounded,
                    size: 32,
                    tooltip: 'Show in folder',
                    onPressed: () => FileActions.showInFolder(d.path),
                  ),
                  _MoreButton(size: 32, onSelected: (a) => _act(a, d)),
                ],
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
      padding: const EdgeInsets.only(bottom: 40),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: compact ? 2 : 3,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: compact ? 1.25 : 1.8,
      ),
      itemCount: data.length,
      itemBuilder: (_, i) {
        final d = data[i];
        return Container(
          decoration: BoxDecoration(
            color: c.bg1,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.line),
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  ExtChip(name: d.name, type: d.fileType, size: 48, radius: 13),
                  _MoreButton(size: 30, onSelected: (a) => _act(a, d)),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                d.name,
                style: c.text.uiBase().copyWith(fontWeight: FontWeight.w500),
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 5),
              Text('${fmtBytes(d.totalBytes)} · ${timeAgo(d.completedAt)}', style: c.text.monoSm()),
            ],
          ),
        );
      },
    );
  }

  void _act(_Action a, CompletedDownload d) {
    switch (a) {
      case _Action.open:
        FileActions.open(d.path);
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
        setState(() {});
    }
  }
}

enum _Action { open, showInFolder, copyLink, downloadAgain, remove }

/// The ⋯ on a finished download.
class _MoreButton extends StatelessWidget {
  const _MoreButton({required this.size, required this.onSelected});

  final double size;
  final ValueChanged<_Action> onSelected;

  @override
  Widget build(BuildContext context) {
    return SIconBtn(
      icon: Icons.more_horiz_rounded,
      size: size,
      tooltip: 'More',
      onPressed: () => _show(context),
    );
  }

  Future<void> _show(BuildContext context) async {
    final c = context.colors;
    final box = context.findRenderObject()! as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final at = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
    PopupMenuItem<_Action> item(_Action a, IconData icon, String label, {Color? color}) =>
        PopupMenuItem(
          value: a,
          height: 36,
          child: Row(
            children: [
              Icon(icon, size: 16, color: color ?? c.mid),
              const SizedBox(width: 10),
              Text(label, style: c.text.uiBase(color: color ?? c.hi).copyWith(fontSize: 13)),
            ],
          ),
        );
    final picked = await showMenu<_Action>(
      context: context,
      position: RelativeRect.fromRect(at & box.size, Offset.zero & overlay.size),
      color: c.bg2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: c.line),
      ),
      items: [
        item(_Action.open, Icons.open_in_new_rounded, 'Open'),
        item(_Action.showInFolder, Icons.folder_open_rounded, 'Show in folder'),
        item(_Action.copyLink, Icons.link_rounded, 'Copy link'),
        item(_Action.downloadAgain, Icons.download_rounded, 'Download again'),
        const PopupMenuDivider(height: 8),
        item(
          _Action.remove,
          Icons.remove_circle_outline_rounded,
          'Remove from list',
          color: c.danger,
        ),
      ],
    );
    if (picked != null) onSelected(picked);
  }
}
