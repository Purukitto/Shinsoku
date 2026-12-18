import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../providers/downloads_provider.dart';
import '../../widgets/list_tools.dart';
import '../widgets/download_row.dart';

/// Downloading on desktop: the header, the throughput strip and the table.
/// The header and the column names stay put while the rows scroll.
class ActiveScreen extends ConsumerStatefulWidget {
  const ActiveScreen({super.key, required this.onOpenDetail, this.selectedId});

  final ValueChanged<String> onOpenDetail;

  /// The download the right-hand pane shows.
  final String? selectedId;

  @override
  ConsumerState<ActiveScreen> createState() => _ActiveScreenState();
}

class _ActiveScreenState extends ConsumerState<ActiveScreen> {
  final _selectedRow = GlobalKey();

  @override
  void didUpdateWidget(ActiveScreen old) {
    super.didUpdateWidget(old);
    if (widget.selectedId != null && widget.selectedId != old.selectedId) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  /// Scrolls the selected row into view, as little as it takes: the arrow keys
  /// can move the selection past the edge of the list.
  void _reveal() {
    final row = _selectedRow.currentContext;
    if (row == null || !row.mounted) return;
    const d = Duration(milliseconds: 120);
    Scrollable.ensureVisible(
      row,
      duration: d,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
    Scrollable.ensureVisible(
      row,
      duration: d,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Only the ordered id list — this rebuilds on structural changes, not on
    // every progress tick. Each row watches its own item by id.
    final ids = ref.watch(visibleDownloadIdsProvider);
    final lines = linesOf(ids, ref.watch(activeSectionsProvider));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ActivePageHeader(shown: ids.length),
        const RepaintBoundary(child: ThroughputStrip()),
        const DownloadTableHeader(),
        Expanded(
          child: ids.isEmpty
              ? const SingleChildScrollView(child: NoMatches())
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: lines.length,
                  itemBuilder: (context, i) {
                    final line = lines[i];
                    if (line.head case final head?) return SectionHead(head);
                    final id = line.id!;
                    final selected = id == widget.selectedId;
                    return RepaintBoundary(
                      key: selected ? _selectedRow : null,
                      child: DownloadRow(
                        key: ValueKey(id),
                        id: id,
                        index: line.shade,
                        selected: selected,
                        onOpen: () => widget.onOpenDetail(id),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
