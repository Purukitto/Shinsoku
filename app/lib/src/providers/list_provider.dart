import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/list_query.dart';

/// What the search box and the kind of file narrow the lists down to. Kept for
/// the session only; the sort orders live in Settings.
class ListFilterNotifier extends Notifier<ListFilter> {
  @override
  ListFilter build() => const ListFilter();

  void setSearch(String text) => state = state.withSearch(text);

  void setKind(FileKind? kind) => state = state.withKind(kind);

  void setState(ActiveState? s) => state = state.withState(s);

  void clearSearch() => setSearch('');
}

final listFilterProvider = NotifierProvider<ListFilterNotifier, ListFilter>(ListFilterNotifier.new);
