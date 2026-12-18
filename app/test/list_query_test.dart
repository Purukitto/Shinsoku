import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/models/download_item.dart';
import 'package:shinsoku/src/models/list_query.dart';
import 'package:shinsoku/src/services/settings_service.dart';

DownloadItem item(
  String id,
  String name, {
  DownloadStatus status = DownloadStatus.paused,
  int size = 0,
  int addedDay = 1,
  String host = 'example.com',
}) => DownloadItem(
  id: id,
  name: name,
  host: host,
  fileType: FileType.unknown,
  totalBytes: size,
  downloadedBytes: 0,
  speedBps: 0,
  peakBps: 0,
  status: status,
  connections: 1,
  segments: const [],
  speedHistory: const [],
  addedAt: DateTime(2026, 12, addedDay),
);

CompletedDownload done(String name, FileType type, {int size = 1, int day = 1}) =>
    CompletedDownload(
      name: name,
      host: 'example.com',
      fileType: type,
      totalBytes: size,
      avgSpeedBps: 1,
      completedAt: DateTime(2026, 12, day),
    );

List<String> ids(List<DownloadItem> items) => [for (final i in items) i.id];

void main() {
  group('search', () {
    test('matches every word typed, in the name, site or link, whatever the case', () {
      bool m(String q) => matchesSearch(
        q,
        name: 'Ubuntu-24.04-desktop.iso',
        host: 'releases.ubuntu.com',
        url: 'https://releases.ubuntu.com/24.04/ubuntu.iso?mirror=eu',
      );
      expect(m(''), isTrue);
      expect(m('   '), isTrue);
      expect(m('ubuntu'), isTrue);
      expect(m('DESKTOP iso'), isTrue);
      expect(m('releases'), isTrue);
      expect(m('mirror=eu'), isTrue);
      expect(m('ubuntu fedora'), isFalse);
      expect(m('server'), isFalse);
    });

    test('a kind of file narrows Completed only', () {
      final filter = const ListFilter().withKind(FileKind.video);
      expect(filter.showsDone(done('a.mp4', FileType.video)), isTrue);
      expect(filter.showsDone(done('a.zip', FileType.archive)), isFalse);
      expect(filter.showsActive(item('a', 'a.zip')), isTrue);
      expect(filter.withSearch('mp4').showsDone(done('b.mp4', FileType.video)), isTrue);
      expect(filter.withSearch('mp4').showsDone(done('b.mkv', FileType.video)), isFalse);
    });
  });

  group('Downloading order', () {
    // newest first, as the engine lists them
    final list = [
      item('q', 'queued.bin', status: DownloadStatus.queued, size: 50, addedDay: 5),
      item('p', 'Paused.bin', status: DownloadStatus.paused, size: 300, addedDay: 4),
      item('r1', 'b-running.bin', status: DownloadStatus.downloading, size: 0, addedDay: 3),
      item('e', 'error.bin', status: DownloadStatus.error, size: 10, addedDay: 2),
      item('r2', 'a-running.bin', status: DownloadStatus.downloading, size: 70, addedDay: 1),
    ];

    test('by status: running, failed, paused, then waiting, newest first within each', () {
      expect(ids(sortActive(list, ActiveSort.status)), ['r1', 'r2', 'e', 'p', 'q']);
    });

    test('a list sorted by status falls into one section per state', () {
      final sorted = sortActive(list, ActiveSort.status);
      expect(sectionsOf([for (final d in sorted) ActiveState.of(d)]), [
        (state: ActiveState.running, start: 0, count: 2),
        (state: ActiveState.failed, start: 2, count: 1),
        (state: ActiveState.paused, start: 3, count: 1),
        (state: ActiveState.waiting, start: 4, count: 1),
      ]);
      expect(sectionsOf(const []), isEmpty);
    });

    test('by when they were added', () {
      expect(ids(sortActive(list, ActiveSort.newest)), ['q', 'p', 'r1', 'e', 'r2']);
      expect(ids(sortActive(list, ActiveSort.oldest)), ['r2', 'e', 'r1', 'p', 'q']);
    });

    test('by name, whatever the case, and by size with unknown sizes last', () {
      expect(ids(sortActive(list, ActiveSort.name)), ['r2', 'r1', 'e', 'p', 'q']);
      expect(ids(sortActive(list, ActiveSort.size)), ['p', 'r2', 'q', 'e', 'r1']);
    });

    test('ties keep the order they came in, however long the list', () {
      final many = [for (var i = 0; i < 200; i++) item('$i', 'same.bin')];
      expect(ids(sortActive(many, ActiveSort.name)), ids(many));
    });
  });

  test('Completed order', () {
    final list = [
      done('b.zip', FileType.archive, size: 5, day: 3),
      done('C.mp4', FileType.video, size: 900, day: 2),
      done('a.iso', FileType.iso, size: 40, day: 1),
    ];
    List<String> names(List<CompletedDownload> l) => [for (final d in l) d.name];
    expect(names(sortDone(list, DoneSort.newest)), ['b.zip', 'C.mp4', 'a.iso']);
    expect(names(sortDone(list, DoneSort.oldest)), ['a.iso', 'C.mp4', 'b.zip']);
    expect(names(sortDone(list, DoneSort.name)), ['a.iso', 'b.zip', 'C.mp4']);
    expect(names(sortDone(list, DoneSort.size)), ['C.mp4', 'a.iso', 'b.zip']);
  });

  test('the Library counts each kind there is, disk images with applications', () {
    final counts = countKinds([
      done('a.zip', FileType.archive),
      done('b.iso', FileType.iso),
      done('c.exe', FileType.app),
      done('d.mp4', FileType.video),
      done('e.zip', FileType.archive),
      done('f', FileType.unknown),
    ]);
    expect(counts, {FileKind.video: 1, FileKind.app: 2, FileKind.archive: 2, FileKind.other: 1});
    // in the Library's order, whatever order they finished in
    expect(counts.keys.toList(), [FileKind.video, FileKind.app, FileKind.archive, FileKind.other]);
  });

  test('the sort orders are kept in settings, and an unknown one falls back', () {
    final s = AppSettings.fromJson(
      const AppSettings(activeSort: ActiveSort.name, doneSort: DoneSort.size).toJson(),
    );
    expect(s.activeSort, ActiveSort.name);
    expect(s.doneSort, DoneSort.size);
    final old = AppSettings.fromJson(const {'activeSort': 'speed'});
    expect(old.activeSort, ActiveSort.status);
    expect(old.doneSort, DoneSort.newest);
  });

  group('states', () {
    final list = [
      item('r', 'a', status: DownloadStatus.downloading),
      item('w', 'b', status: DownloadStatus.queued),
      item('p', 'c', status: DownloadStatus.paused),
      item('p2', 'd', status: DownloadStatus.paused),
      item('done', 'e', status: DownloadStatus.completed),
    ];

    test('are counted, leaving out finished downloads and states with none', () {
      expect(countStates(list), {
        ActiveState.running: 1,
        ActiveState.waiting: 1,
        ActiveState.paused: 2,
      });
    });

    test('say where things stand in one line', () {
      expect(
        activeSummary(countStates(list), '12.0 MB/s'),
        '1 running at 12.0 MB/s · 1 waiting · 2 paused',
      );
      expect(activeSummary(const {ActiveState.failed: 3}, '0 KB/s'), '3 failed');
      expect(activeSummary(const {}, '0 KB/s'), 'Nothing to download');
    });

    test('narrow Downloading alongside the search', () {
      final paused = const ListFilter().withState(ActiveState.paused);
      expect(
        [
          for (final d in list)
            if (paused.showsActive(d)) d.id,
        ],
        ['p', 'p2'],
      );
      expect(
        [
          for (final d in list)
            if (paused.withSearch('d').showsActive(d)) d.id,
        ],
        ['p2'],
      );
    });
  });

  test('finished downloads are grouped by day', () {
    final now = DateTime(2026, 12, 16, 9);
    expect(dayGroup(DateTime(2026, 12, 16, 0, 5), now), 'Today');
    expect(dayGroup(DateTime(2026, 12, 15, 23, 50), now), 'Yesterday');
    expect(dayGroup(DateTime(2026, 12, 11), now), 'This week');
    expect(dayGroup(DateTime(2026, 11, 2), now), 'Earlier');
  });
}
