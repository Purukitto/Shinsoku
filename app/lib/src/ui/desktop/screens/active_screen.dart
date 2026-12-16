import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../providers/downloads_provider.dart';
import '../../widgets/list_tools.dart';
import '../widgets/download_row.dart';

/// Downloading on desktop: the header, the throughput strip and the table.
/// The header and the column names stay put while the rows scroll.
class ActiveScreen extends ConsumerWidget {
  const ActiveScreen({super.key, required this.onOpenDetail, this.selectedId});

  final ValueChanged<String> onOpenDetail;

  /// The download the right-hand pane shows.
  final String? selectedId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only the ordered id list — this rebuilds on structural changes, not on
    // every progress tick. Each row watches its own item by id.
    final ids = ref.watch(visibleDownloadIdsProvider);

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
                  itemCount: ids.length,
                  itemBuilder: (context, i) {
                    final id = ids[i];
                    return RepaintBoundary(
                      child: DownloadRow(
                        key: ValueKey(id),
                        id: id,
                        index: i,
                        selected: id == selectedId,
                        onOpen: () => onOpenDetail(id),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
