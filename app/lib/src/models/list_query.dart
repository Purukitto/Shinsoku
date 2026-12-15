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

/// Order of the Downloading list.
enum ActiveSort {
  /// Running first, then stopped, then waiting; newest first within each.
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
  DownloadStatus.paused || DownloadStatus.error => 1,
  DownloadStatus.queued => 2,
  DownloadStatus.completed => 3,
};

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

/// What narrows the lists down: the search box, and on Completed a kind of file.
class ListFilter {
  const ListFilter({this.search = '', this.kind});

  final String search;

  /// Completed shows only this kind; null shows every kind.
  final FileKind? kind;

  bool get searching => search.trim().isNotEmpty;

  ListFilter withSearch(String search) => ListFilter(search: search, kind: kind);

  ListFilter withKind(FileKind? kind) => ListFilter(search: search, kind: kind);

  bool showsDone(CompletedDownload d) =>
      (kind == null || FileKind.of(d.fileType) == kind) &&
      matchesSearch(search, name: d.name, host: d.host, url: d.url);

  bool showsActive(DownloadItem d) => matchesSearch(search, name: d.name, host: d.host, url: d.url);
}
