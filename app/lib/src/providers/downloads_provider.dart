import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show AnyhowException;
import 'package:path_provider/path_provider.dart';
import '../models/download_item.dart';
import '../models/list_query.dart';
import '../rust/api.dart' as rust;
import '../rust/engine/download.dart' as rd;
import '../services/storage_service.dart';
import 'list_provider.dart';
import 'network_provider.dart';
import 'settings_provider.dart';

/// Single engine instance. Requires `RustLib.init()` (see main). Overridden in
/// `main()` with the persistent store path; this fallback runs in-memory.
final engineProvider = Provider<rust.ShinsokuEngine>((ref) => rust.createEngine(dbPath: ''));

/// Reads a link's name and size for the Add dialog, sending the headers the
/// download will (a cookie or a login); swapped out by the screenshot harness
/// and tests.
typedef ProbeLink = Future<rd.ProbeResult> Function(String url, List<(String, String)> headers);

final probeProvider = Provider<ProbeLink>(
  (ref) =>
      (url, headers) => rust.probeUrl(url: url, headers: headers),
);

/// Where a new download would be saved and whether its name is taken there,
/// for the Add dialog; swapped out by the screenshot harness and tests.
typedef DestinationLookup =
    Future<rd.Destination> Function({
      required String dir,
      required String name,
      String? mimeType,
      required bool folderChosen,
    });

final destinationProvider = Provider<DestinationLookup>(
  (ref) =>
      ({required dir, required name, mimeType, required folderChosen}) => rust.planDestination(
        engine: ref.read(engineProvider),
        destDir: dir,
        filename: name,
        mimeType: mimeType,
        folderChosen: folderChosen,
      ),
);

/// Android side of storage (see `ShinsokuApplication.kt`).
const _storage = MethodChannel('shinsoku/storage');

/// Where new downloads go: the folder picked in Settings, else the default.
final downloadDirProvider = FutureProvider<String>(
  (ref) async => (await ref.watch(saveTargetProvider.future)).path,
);

/// Where new downloads go, and on Android whether each finished file is then
/// moved into a picked folder (see [PickedFolder]): the hidden folder when it
/// is on, else the folder picked in Settings, else the default.
final saveTargetProvider = FutureProvider<PickedFolder>((ref) async {
  final s = ref.watch(
    settingsProvider.select(
      (s) => (
        dir: s.downloadDir,
        tree: s.downloadTree,
        label: s.downloadLabel,
        hidden: s.hiddenFolder,
      ),
    ),
  );
  if (Platform.isAndroid && s.hidden) {
    if (await ref.watch(hiddenDirProvider.future) case final dir?) {
      return PickedFolder(path: dir, label: hiddenLabel);
    }
  }
  if (s.dir.isNotEmpty) {
    try {
      final dir = (await Directory(s.dir).create(recursive: true)).path;
      // a picked folder's grant goes when the app is reinstalled
      if (s.tree.isEmpty || await AndroidStorage.granted(s.tree)) {
        return PickedFolder(path: dir, tree: s.tree, label: s.label);
      }
    } catch (_) {
      /* gone or read-only, like an unplugged drive: use the default instead */
    }
  }
  return PickedFolder(path: await ref.watch(defaultDownloadDirProvider.future));
});

/// Android: Shinsoku's own folder, which the gallery and other apps don't see.
final hiddenDirProvider = FutureProvider<String?>(
  (ref) async => Platform.isAndroid ? AndroidStorage.hiddenDir() : null,
);

/// Default dest: a Shinsoku folder in the shared Download folder on Android, the
/// OS Downloads dir on desktop, else app documents.
final defaultDownloadDirProvider = FutureProvider<String>((ref) async {
  if (Platform.isAndroid) {
    try {
      final root = await _storage.invokeMethod<String>('downloadsDir');
      final dir = await Directory('$root/Shinsoku').create(recursive: true);
      return dir.path;
    } catch (_) {
      /* shared storage unavailable: fall back to the app's own folder below */
    }
  }
  try {
    final dir = await getDownloadsDirectory();
    if (dir != null) return dir.path;
  } catch (_) {
    /* not supported on this platform */
  }
  return (await getApplicationDocumentsDirectory()).path;
});

/// Completed downloads, newest first. Repopulated on launch from the engine's
/// persisted store (see `_refresh`), so history survives restarts. Screens read
/// it through [completedProvider], which rebuilds when it changes.
final List<CompletedDownload> completedDownloads = [];

/// [completedDownloads] as it stands; rebuilds when a download finishes or a
/// finished one leaves the list. The list changes before the state that
/// signals it, so a rebuild always sees the change.
final completedProvider = Provider<List<CompletedDownload>>((ref) {
  ref.watch(
    downloadsProvider.select(
      (l) => l
          .where((i) => i.status == DownloadStatus.completed)
          // a checksum arrives after the file is done
          .map((i) => '${i.id}:${i.checksum != null}')
          .join(' '),
    ),
  );
  return List.unmodifiable(completedDownloads);
});

// ── mapping: Rust types → Dart view model ─────────────────────────────────────

DownloadStatus _status(rd.DownloadStatus s) => switch (s) {
  rd.DownloadStatus.queued => DownloadStatus.queued,
  rd.DownloadStatus.downloading => DownloadStatus.downloading,
  rd.DownloadStatus.paused => DownloadStatus.paused,
  rd.DownloadStatus.completed => DownloadStatus.completed,
  rd.DownloadStatus.error => DownloadStatus.error,
};

FileType _fileType(String s) => switch (s) {
  'video' => FileType.video,
  'archive' => FileType.archive,
  'app' => FileType.app,
  'audio' => FileType.audio,
  'image' => FileType.image,
  'doc' => FileType.doc,
  'iso' => FileType.iso,
  _ => FileType.unknown,
};

double _segProgress(rd.SegmentInfo s) {
  final range = (s.endByte - s.startByte).toInt();
  if (range <= 0) return 0.0;
  return (s.downloadedBytes.toInt() / range).clamp(0.0, 1.0);
}

String? _header(List<(String, String)> headers, String name) {
  for (final (k, v) in headers) {
    if (k.toLowerCase() == name) return v;
  }
  return null;
}

DownloadItem _map(rd.DownloadItem r) => DownloadItem(
  id: r.id,
  name: r.filename,
  url: r.url,
  path: r.destPath,
  folder: r.destDir,
  referrer: _header(r.headers, 'referer'),
  host: r.host,
  fileType: _fileType(r.fileType),
  totalBytes: r.totalBytes.toInt(),
  downloadedBytes: r.downloadedBytes.toInt(),
  speedBps: r.speedBps.toInt(),
  peakBps: r.peakBps.toInt(),
  status: _status(r.status),
  connections: r.connections,
  segments: r.segments.map((s) => SegmentInfo(index: s.index, progress: _segProgress(s))).toList(),
  speedHistory: r.speedHistory.map((e) => e.toInt()).toList(),
  addedAt: DateTime.fromMillisecondsSinceEpoch(r.addedAtMs),
  completedAt: r.completedAtMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(r.completedAtMs!),
  checksum: r.checksum,
  checksumAlgo: r.checksumAlgo,
  checksumVerified: r.checksumVerified,
  isHls: r.kind == rd.DownloadKind.hls,
  segmentTotal: r.segmentTotal,
  segmentDone: r.segmentDone,
  error: r.error,
  retryCount: r.retryCount,
  scheduled: r.scheduled,
  linkExpired: r.linkExpired,
  skipped: r.skipped,
  moveTo: r.moveTo,
);

// ── live download list ────────────────────────────────────────────────────────

class DownloadsNotifier extends Notifier<List<DownloadItem>> {
  StreamSubscription<rd.DownloadProgress>? _sub;
  bool _refreshScheduled = false;
  final Set<String> _recordedComplete = {};

  /// Downloads are held for the network (see [networkHoldProvider]).
  bool _held = false;

  /// Finished files being moved into a picked folder.
  final Set<String> _moving = {};

  @override
  List<DownloadItem> build() {
    final engine = ref.watch(engineProvider);
    _sub = rust.subscribeProgress(engine: engine).listen(_onProgress);
    ref.onDispose(() => _sub?.cancel());
    _held = ref.read(networkHoldProvider);
    ref.listen(networkHoldProvider, (_, held) {
      _held = held;
      rust.setNetworkHold(engine: engine, on_: held);
      state = [for (final i in state) i.copyWith(networkHeld: held)];
    }, fireImmediately: true);
    _refresh();
    return const [];
  }

  /// Full sync from the engine (startup + structural changes).
  Future<void> _refresh() async {
    final engine = ref.read(engineProvider);
    final items = [
      for (final r in await rust.getDownloads(engine: engine)) _map(r).copyWith(networkHeld: _held),
    ];
    for (final it in items) {
      if (it.status == DownloadStatus.completed) _recordComplete(it);
    }
    state = items;
    _moveFinished(items);
  }

  /// Moves finished files into the picked folders they're bound for, once
  /// hashed (the hash reads the file where it was saved). One that can't be
  /// moved stays where it is and is tried again on the next start.
  void _moveFinished(List<DownloadItem> items) {
    for (final it in items) {
      final tree = it.moveTo;
      if (tree == null || it.status != DownloadStatus.completed) continue;
      if (it.checksum == null && !it.skipped) continue;
      if (!_moving.add(it.id)) continue;
      _moveOne(it, tree);
    }
  }

  Future<void> _moveOne(DownloadItem it, String tree) async {
    try {
      // a category subfolder under the download folder goes along
      final parent = File(it.path).parent.path;
      final rel = parent.length > it.folder.length && parent.startsWith(it.folder)
          ? parent.substring(it.folder.length + 1)
          : '';
      final moved = await AndroidStorage.moveInto(it.path, tree, rel);
      rust.relocateDownload(
        engine: ref.read(engineProvider),
        id: it.id,
        destPath: moved.path,
        destDir: moved.dir,
        filename: moved.name,
      );
      await _refresh();
    } catch (_) {
      /* kept where it was saved; tried again on the next start */
    }
  }

  /// Moves a finished download out of the hidden folder into [dir].
  Future<bool> moveOut(String id, String dir) async {
    final it = state.where((i) => i.id == id).firstOrNull;
    if (it == null) return false;
    try {
      final moved = await AndroidStorage.moveTo(it.path, dir);
      rust.relocateDownload(
        engine: ref.read(engineProvider),
        id: id,
        destPath: moved.path,
        destDir: moved.dir,
        filename: moved.name,
      );
      await _refresh();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _scheduleRefresh() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    Future.microtask(() {
      _refreshScheduled = false;
      _refresh();
    });
  }

  void _onProgress(rd.DownloadProgress p) {
    final idx = state.indexWhere((i) => i.id == p.id);
    if (idx < 0) {
      _scheduleRefresh(); // new id → fetch full details
      return;
    }
    final cur = state[idx];
    final newStatus = _status(p.status);
    final total = p.totalBytes.toInt();
    final speed = p.speedBps.toInt();
    // status flip or size becoming known ⇒ refetch full item (name/type/segments)
    final structural =
        newStatus != cur.status ||
        (cur.totalBytes == 0 && total > 0) ||
        // the engine says so again once it has hashed a finished file
        (newStatus == DownloadStatus.completed && cur.checksum == null);

    final next = [...state];
    next[idx] = cur.copyWith(
      downloadedBytes: p.downloadedBytes.toInt(),
      totalBytes: total,
      speedBps: speed,
      peakBps: speed > cur.peakBps ? speed : cur.peakBps,
      status: newStatus,
    );
    // into the history first, so what watches the state finds it there
    if (newStatus == DownloadStatus.completed) _recordComplete(next[idx]);
    state = next;
    if (structural) _scheduleRefresh();
  }

  void _recordComplete(DownloadItem it) {
    final done = it.completedAt ?? DateTime.now();
    final ms = done.difference(it.addedAt).inMilliseconds;
    // the peak isn't stored, so it reads 0 after a restart
    final record = CompletedDownload(
      id: it.id,
      url: it.url,
      name: it.name,
      path: it.path,
      host: it.host,
      fileType: it.fileType,
      totalBytes: it.totalBytes,
      avgSpeedBps: it.skipped
          ? 0
          : ms > 0
          ? it.totalBytes * 1000 ~/ ms
          : it.peakBps,
      completedAt: done,
      checksum: it.checksum,
      checksumAlgo: it.checksumAlgo,
      checksumVerified: it.checksumVerified,
      skipped: it.skipped,
    );
    if (_recordedComplete.add(it.id)) {
      completedDownloads.insert(0, record);
      return;
    }
    // the checksum comes in after the file is done, and the file may move
    final i = completedDownloads.indexWhere((d) => d.id == it.id);
    if (i >= 0 &&
        ((completedDownloads[i].checksum == null && it.checksum != null) ||
            completedDownloads[i].path != it.path ||
            completedDownloads[i].name != it.name)) {
      completedDownloads[i] = record;
    }
  }

  Future<void> add({
    required String url,
    required int connections,
    List<(String, String)> headers = const [],
    String? expectedChecksum,
    bool scheduled = false,
    rd.SaveAs saveAs = const rd.SaveAs(),
  }) async {
    final engine = ref.read(engineProvider);
    final (dir, save) = await _target(saveAs);
    rust.addDownload(
      engine: engine,
      url: url,
      destDir: dir,
      connections: connections,
      headers: headers,
      expectedChecksum: expectedChecksum,
      scheduled: scheduled,
      saveAs: save,
    );
    _refresh();
  }

  /// Queue [urls] in one step, the first to start first; `.m3u8` links go as
  /// streams. A [folder] replaces the download folder for all of them.
  Future<void> addMany({
    required List<String> urls,
    required int connections,
    List<(String, String)> headers = const [],
    bool scheduled = false,
    PickedFolder? folder,
  }) async {
    final engine = ref.read(engineProvider);
    final target = await ref.read(saveTargetProvider.future);
    rust.addDownloads(
      engine: engine,
      urls: urls,
      destDir: target.path,
      connections: connections,
      headers: headers,
      scheduled: scheduled,
      folder: folder?.path,
      moveTo: folder == null ? target.moveTo : folder.moveTo,
    );
    _refresh();
  }

  /// Queue an HLS (M3U8) stream; the engine resolves the playlist and downloads
  /// the highest-bitrate variant. Connection count is engine-chosen.
  Future<void> addStream({
    required String url,
    List<(String, String)> headers = const [],
    String? title,
    bool scheduled = false,
    rd.SaveAs saveAs = const rd.SaveAs(),
  }) async {
    final engine = ref.read(engineProvider);
    final (dir, save) = await _target(saveAs);
    rust.addStream(
      engine: engine,
      url: url,
      destDir: dir,
      headers: headers,
      title: title,
      scheduled: scheduled,
      saveAs: save,
    );
    _refresh();
  }

  /// The download folder, and [saveAs] bound for the picked folder its
  /// finished file moves into, when it picked none of its own.
  Future<(String, rd.SaveAs)> _target(rd.SaveAs saveAs) async {
    final target = await ref.read(saveTargetProvider.future);
    if (saveAs.folder != null || target.moveTo == null) return (target.path, saveAs);
    return (
      target.path,
      rd.SaveAs(
        filename: saveAs.filename,
        folder: saveAs.folder,
        onConflict: saveAs.onConflict,
        moveTo: target.moveTo,
      ),
    );
  }

  /// A link the built-in browser caught, offered to the download waiting for
  /// a new link and then to one whose link expired. Returns the download that
  /// took it, null when none did (it's then a new download), or throws with
  /// why the waiting download refused it.
  Future<String?> takeBrowserLink({
    required String url,
    String? filename,
    List<(String, String)> headers = const [],
    bool stream = false,
  }) async {
    final id = await rust.takeBrowserLink(
      engine: ref.read(engineProvider),
      url: url,
      filename: filename,
      headers: headers,
      stream: stream,
    );
    if (id != null) _refresh();
    return id;
  }

  void pause(String id) {
    rust.pauseDownload(engine: ref.read(engineProvider), id: id);
    _patchStatus(id, DownloadStatus.paused, zeroSpeed: true);
  }

  void resume(String id) {
    rust.resumeDownload(engine: ref.read(engineProvider), id: id);
    _patchStatus(id, DownloadStatus.downloading);
  }

  void remove(String id) {
    rust.removeDownload(engine: ref.read(engineProvider), id: id);
    state = state.where((i) => i.id != id).toList();
  }

  /// Stops every download that is running or waiting to run.
  void pauseAll() {
    rust.pauseAll(engine: ref.read(engineProvider));
    state = [
      for (final i in state)
        i.status == DownloadStatus.downloading || i.status == DownloadStatus.queued
            ? i.copyWith(status: DownloadStatus.paused, speedBps: 0)
            : i,
    ];
  }

  /// Carries on every paused download, and every failed one except those whose
  /// link expired; they start as slots free up.
  void resumeAll() {
    rust.resumeAll(engine: ref.read(engineProvider));
    _refresh();
  }

  /// Drops a finished download from the list and the engine's history; the
  /// file stays where it is.
  void removeCompleted(String id) {
    if (id.isEmpty) return;
    // out of the history first, so what watches the state finds it gone
    completedDownloads.removeWhere((d) => d.id == id);
    _recordedComplete.remove(id);
    remove(id);
  }

  /// Run [id] only during off-peak hours, or (`on == false`) as soon as a slot
  /// is free. The engine may also change its status, so refetch it.
  void setScheduled(String id, bool on) {
    rust.setScheduled(engine: ref.read(engineProvider), id: id, on_: on);
    final idx = state.indexWhere((i) => i.id == id);
    if (idx >= 0) state = [...state]..[idx] = state[idx].copyWith(scheduled: on);
    _refresh();
  }

  /// Point a stopped download at a new link for the same file and resume it.
  /// Returns why the engine refused the link, or null once it is in use.
  Future<String?> refreshLink(String id, String url) async {
    try {
      await rust.refreshDownload(engine: ref.read(engineProvider), id: id, url: url);
    } on AnyhowException catch (e) {
      return e.message;
    }
    _refresh();
    return null;
  }

  /// While [id] is set, the next link the browser extension captures goes to
  /// that download instead of a new one.
  void awaitLink(String? id) => rust.awaitLink(engine: ref.read(engineProvider), id: id);

  /// The download waiting for a captured link; null once one has been taken.
  rust.LinkWait? linkWait() => rust.linkWait(engine: ref.read(engineProvider));

  void _patchStatus(String id, DownloadStatus s, {bool zeroSpeed = false}) {
    final idx = state.indexWhere((i) => i.id == id);
    if (idx < 0) return;
    final next = [...state];
    next[idx] = state[idx].copyWith(status: s, speedBps: zeroSpeed ? 0 : state[idx].speedBps);
    state = next;
  }

  /// No-op: engine runs independent of UI lifecycle (kept for lifecycle callers).
  void setRunning(bool running) {}
}

final downloadsProvider = NotifierProvider<DownloadsNotifier, List<DownloadItem>>(
  DownloadsNotifier.new,
);

/// Throughput sparkline; own timer so only the chart rebuilds.
class GlobalSpeedNotifier extends Notifier<List<int>> {
  Timer? _timer;
  static const _ms = 600;

  @override
  List<int> build() {
    _timer = Timer.periodic(const Duration(milliseconds: _ms), (_) => _tick());
    ref.onDispose(() => _timer?.cancel());
    return List<int>.filled(60, 0);
  }

  void setRunning(bool running) {
    if (running) {
      _timer ??= Timer.periodic(const Duration(milliseconds: _ms), (_) => _tick());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _tick() {
    final sum = ref
        .read(downloadsProvider)
        .where((i) => i.status == DownloadStatus.downloading)
        .fold<int>(0, (a, i) => a + i.speedBps);
    state = [...state.skip(1), sum];
  }
}

final globalSpeedHistoryProvider = NotifierProvider<GlobalSpeedNotifier, List<int>>(
  GlobalSpeedNotifier.new,
);

/// Single download by id; rows watch via `select`.
final downloadItemProvider = Provider.autoDispose.family<DownloadItem?, String>((ref, id) {
  return ref.watch(
    downloadsProvider.select((list) {
      for (final i in list) {
        if (i.id == id) return i;
      }
      return null;
    }),
  );
});

/// Ids of the unfinished downloads the search shows, in the chosen order, as
/// one value-equal string, so the list only rebuilds on structural changes,
/// not every tick.
/// How many unfinished downloads are in each state, and how fast they go in
/// all; the page header, the sidebar and the status bar read it.
typedef ActiveStats = ({Map<ActiveState, int> states, int total, int speedBps});

final activeStatsProvider = Provider.autoDispose<ActiveStats>((ref) {
  final list = ref.watch(downloadsProvider);
  final states = countStates(list);
  return (
    states: states,
    total: states.values.fold(0, (a, n) => a + n),
    speedBps: list
        .where((i) => i.status == DownloadStatus.downloading)
        .fold(0, (a, i) => a + i.speedBps),
  );
});

final visibleDownloadIdsProvider = Provider.autoDispose<List<String>>((ref) {
  final filter = ref.watch(listFilterProvider);
  final order = ref.watch(settingsProvider.select((s) => s.activeSort));
  final csv = ref.watch(
    downloadsProvider.select((list) {
      final shown = list.where(
        (i) => i.status != DownloadStatus.completed && filter.showsActive(i),
      );
      return sortActive(shown, order).map((i) => i.id).join(' ');
    }),
  );
  return csv.isEmpty ? const <String>[] : csv.split(' ');
});

/// The Downloading list's sections, one per state, while it is sorted by
/// status; empty otherwise. Changes only when a download changes state.
final activeSectionsProvider = Provider.autoDispose<List<ListSection>>((ref) {
  if (ref.watch(settingsProvider.select((s) => s.activeSort)) != ActiveSort.status) {
    return const [];
  }
  final ids = ref.watch(visibleDownloadIdsProvider);
  final states = ref.watch(
    downloadsProvider.select((list) {
      final byId = {for (final d in list) d.id: ActiveState.of(d)?.index};
      return ids.map((id) => byId[id] ?? -1).join(',');
    }),
  );
  if (states.isEmpty) return const [];
  return sectionsOf([
    for (final i in states.split(',').map(int.parse)) i < 0 ? null : ActiveState.values[i],
  ]);
});

/// What Pause all and Resume all would act on, so each can be turned off when
/// there is nothing for it.
typedef BulkState = ({bool canPause, bool canResume});

final bulkStateProvider = Provider.autoDispose<BulkState>(
  (ref) => ref.watch(
    downloadsProvider.select(
      (list) => (
        canPause: list.any(
          (i) => i.status == DownloadStatus.downloading || i.status == DownloadStatus.queued,
        ),
        canResume: list.any(
          (i) =>
              i.status == DownloadStatus.paused ||
              (i.status == DownloadStatus.error && !i.linkExpired),
        ),
      ),
    ),
  ),
);

/// Space on the drive new downloads go to, looked at again every half minute;
/// null when the system can't say.
final diskSpaceProvider = StreamProvider.autoDispose<rust.DiskSpace?>((ref) async* {
  final dir = await ref.watch(downloadDirProvider.future);
  while (true) {
    try {
      yield await rust.diskSpace(path: dir);
    } catch (_) {
      yield null;
    }
    await Future<void>.delayed(const Duration(seconds: 30));
  }
});

/// Live full item for detail; polls while open, auto-disposes.
final liveDownloadProvider = StreamProvider.autoDispose.family<DownloadItem?, String>((ref, id) {
  final engine = ref.watch(engineProvider);
  late final StreamController<DownloadItem?> ctrl;
  Timer? timer;

  Future<void> poll() async {
    final it = await rust.getDownload(engine: engine, id: id);
    if (!ctrl.isClosed) ctrl.add(it == null ? null : _map(it));
  }

  ctrl = StreamController<DownloadItem?>(
    onListen: () {
      poll();
      timer = Timer.periodic(const Duration(milliseconds: 400), (_) => poll());
    },
  );
  ref.onDispose(() {
    timer?.cancel();
    ctrl.close();
  });
  return ctrl.stream;
});
