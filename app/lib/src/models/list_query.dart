import 'download_item.dart';

/// The kinds of file finished downloads are grouped by: the Library in the
/// sidebar, and the type filter on a phone. Same buckets as the engine's
/// category folders, so disk images sit with applications.
enum FileKind {
  video('Video'),
  audio('Music & Audio'),
  image('Images'),
  doc('Documents'),
  app('Applications'),
  archive('Archives'),
  other('Other');

  const FileKind(this.label);

  final String label;

  static FileKind of(FileType t) => switch (t) {
    FileType.video => video,
    FileType.audio => audio,
    FileType.image => image,
    FileType.doc => doc,
    FileType.app || FileType.iso => app,
    FileType.archive => archive,
    FileType.unknown => other,
  };
}

/// How many finished downloads there are of each kind, in [FileKind] order,
/// leaving out kinds with none.
Map<FileKind, int> countKinds(Iterable<CompletedDownload> done) {
  final counts = <FileKind, int>{};
  for (final d in done) {
    final k = FileKind.of(d.fileType);
    counts[k] = (counts[k] ?? 0) + 1;
  }
  return {for (final k in FileKind.values) k: ?counts[k]};
}

/// Where an unfinished download stands: the sidebar's By state, and the
/// chips above a phone's list.
enum ActiveState {
  running('Running'),
  waiting('Waiting'),
  paused('Paused'),
  failed('Failed');

  const ActiveState(this.label);

  final String label;

  /// Null for a finished download.
  static ActiveState? of(DownloadItem d) => switch (d.status) {
    DownloadStatus.downloading => running,
    DownloadStatus.queued => waiting,
    DownloadStatus.paused => paused,
    DownloadStatus.error => failed,
    DownloadStatus.completed => null,
  };
}

/// How many unfinished downloads there are in each state, leaving out states
/// with none.
Map<ActiveState, int> countStates(Iterable<DownloadItem> items) {
  final counts = <ActiveState, int>{};
  for (final d in items) {
    final s = ActiveState.of(d);
    if (s != null) counts[s] = (counts[s] ?? 0) + 1;
  }
  return {for (final s in ActiveState.values) s: ?counts[s]};
}

/// The line under Downloading's title: "4 running at 67.4 MB/s · 1 paused".
String activeSummary(Map<ActiveState, int> states, String speed) {
  final parts = [
    if (states[ActiveState.running] case final n?) '$n running at $speed',
    if (states[ActiveState.waiting] case final n?) '$n waiting',
    if (states[ActiveState.paused] case final n?) '$n paused',
    if (states[ActiveState.failed] case final n?) '$n failed',
  ];
  return parts.isEmpty ? 'Nothing to download' : parts.join(' · ');
}

/// Which day heading a finished download sits under, when Completed is in
/// date order.
String dayGroup(DateTime at, DateTime now) {
  final day = DateTime(at.year, at.month, at.day);
  final today = DateTime(now.year, now.month, now.day);
  final days = today.difference(day).inDays;
  return days <= 0
      ? 'Today'
      : days == 1
      ? 'Yesterday'
      : days < 7
      ? 'This week'
      : 'Earlier';
}

/// Order of the Downloading list.
enum ActiveSort {
  /// Running first, then failed, paused and waiting; newest first within each.
  status('By status'),
  newest('Newest first'),
  oldest('Oldest first'),
  name('By name'),
  size('Largest first');

  const ActiveSort(this.label);

  final String label;
}

/// Order of the Completed list.
enum DoneSort {
  newest('Newest first'),
  oldest('Oldest first'),
  name('By name'),
  size('Largest first');

  const DoneSort(this.label);

  final String label;
}

/// Whether a download matches the search box: every word typed appears in its
/// name, site or link, whatever the case.
bool matchesSearch(String query, {required String name, String host = '', String url = ''}) {
  final words = query.toLowerCase().split(' ').where((w) => w.isNotEmpty);
  if (words.isEmpty) return true;
  final text = '$name\n$host\n$url'.toLowerCase();
  return words.every(text.contains);
}

int _statusRank(DownloadStatus s) => switch (s) {
  DownloadStatus.downloading => 0,
  DownloadStatus.error => 1,
  DownloadStatus.paused => 2,
  DownloadStatus.queued => 3,
  DownloadStatus.completed => 4,
};

/// A run of one state in a list sorted by status: what its header says, and
/// where its downloads are.
typedef ListSection = ({ActiveState state, int start, int count});

/// The runs in [states], the states of a list's downloads in its order; a
/// finished download (null) joins no run.
List<ListSection> sectionsOf(List<ActiveState?> states) {
  final out = <ListSection>[];
  for (var i = 0; i < states.length; i++) {
    final s = states[i];
    if (s == null) continue;
    if (out.isNotEmpty && out.last.state == s && out.last.start + out.last.count == i) {
      final last = out.removeLast();
      out.add((state: s, start: last.start, count: last.count + 1));
    } else {
      out.add((state: s, start: i, count: 1));
    }
  }
  return out;
}

int _byName(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());

/// Sorts keeping ties in the order they came in (the engine's, newest first);
/// `List.sort` alone may shuffle them.
List<T> _stableSort<T>(Iterable<T> items, int Function(T a, T b) compare) {
  final indexed = items.indexed.toList()
    ..sort((a, b) {
      final c = compare(a.$2, b.$2);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [for (final (_, it) in indexed) it];
}

/// [items] in the Downloading list's [order]. Sizes not known yet go last.
List<DownloadItem> sortActive(Iterable<DownloadItem> items, ActiveSort order) =>
    _stableSort(items, switch (order) {
      ActiveSort.status => (a, b) => _statusRank(a.status).compareTo(_statusRank(b.status)),
      ActiveSort.newest => (a, b) => b.addedAt.compareTo(a.addedAt),
      ActiveSort.oldest => (a, b) => a.addedAt.compareTo(b.addedAt),
      ActiveSort.name => (a, b) => _byName(a.name, b.name),
      ActiveSort.size => (a, b) => b.totalBytes.compareTo(a.totalBytes),
    });

/// [items] in the Completed list's [order].
List<CompletedDownload> sortDone(Iterable<CompletedDownload> items, DoneSort order) =>
    _stableSort(items, switch (order) {
      DoneSort.newest => (a, b) => b.completedAt.compareTo(a.completedAt),
      DoneSort.oldest => (a, b) => a.completedAt.compareTo(b.completedAt),
      DoneSort.name => (a, b) => _byName(a.name, b.name),
      DoneSort.size => (a, b) => b.totalBytes.compareTo(a.totalBytes),
    });

/// What narrows the lists down: the search box, on Downloading a state, and
/// on Completed a kind of file.
class ListFilter {
  const ListFilter({this.search = '', this.kind, this.state});

  final String search;

  /// Completed shows only this kind; null shows every kind.
  final FileKind? kind;

  /// Downloading shows only this state; null shows every state.
  final ActiveState? state;

  bool get searching => search.trim().isNotEmpty;

  ListFilter withSearch(String search) => ListFilter(search: search, kind: kind, state: state);

  ListFilter withKind(FileKind? kind) => ListFilter(search: search, kind: kind, state: state);

  ListFilter withState(ActiveState? state) => ListFilter(search: search, kind: kind, state: state);

  bool showsDone(CompletedDownload d) =>
      (kind == null || FileKind.of(d.fileType) == kind) &&
      matchesSearch(search, name: d.name, host: d.host, url: d.url);

  bool showsActive(DownloadItem d) =>
      (state == null || ActiveState.of(d) == state) &&
      matchesSearch(search, name: d.name, host: d.host, url: d.url);
}
