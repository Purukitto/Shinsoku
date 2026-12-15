import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../providers/downloads_provider.dart';
import '../../widgets/list_tools.dart';
import '../widgets/download_row.dart';
import '../widgets/speed_hero.dart';

class ActiveScreen extends ConsumerWidget {
  const ActiveScreen({super.key, required this.onOpenDetail});

  final ValueChanged<String> onOpenDetail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only the ordered id list — this rebuilds on structural changes, not on
    // every progress tick. Each row watches its own item by id.
    final ids = ref.watch(visibleDownloadIdsProvider);

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
      // the throughput hero, the list's header, then the rows or a no-match note
      itemCount: 2 + (ids.isEmpty ? 1 : ids.length),
      itemBuilder: (context, i) {
        if (i == 0) return const RepaintBoundary(child: SpeedHero());
        if (i == 1) return ActiveListHeader(shown: ids.length);
        if (ids.isEmpty) return const NoMatches();
        final id = ids[i - 2];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: RepaintBoundary(
            child: DownloadRow(key: ValueKey(id), id: id, onOpen: () => onOpenDetail(id)),
          ),
        );
      },
    );
  }
}
