import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shinsoku/src/services/storage_service.dart';
import 'package:shinsoku/src/models/format.dart';
import 'package:shinsoku/src/models/download_item.dart';
import 'package:shinsoku/src/models/list_query.dart';
import 'package:shinsoku/src/platform.dart';
import 'package:shinsoku/src/providers/autostart_provider.dart';
import 'package:shinsoku/src/providers/capture_provider.dart';
import 'package:shinsoku/src/providers/downloads_provider.dart';
import 'package:shinsoku/src/providers/list_provider.dart';
import 'package:shinsoku/src/providers/quick_add_provider.dart';
import 'package:shinsoku/src/providers/settings_provider.dart';
import 'package:shinsoku/src/providers/version_provider.dart';
import 'package:shinsoku/src/rust/api.dart' as rust;
import 'package:shinsoku/src/rust/engine/download.dart' as rd;
import 'package:shinsoku/src/services/autostart_service.dart';
import 'package:shinsoku/src/services/capture_service.dart';
import 'package:shinsoku/src/services/extension_installer.dart';
import 'package:shinsoku/src/services/settings_service.dart';
import 'package:shinsoku/src/services/tray_service.dart';
import 'package:shinsoku/src/ui/desktop/desktop_shell.dart';
import 'package:shinsoku/src/ui/desktop/modals/add_many_modal.dart';
import 'package:shinsoku/src/ui/desktop/modals/add_modal.dart';
import 'package:shinsoku/src/ui/desktop/modals/pair_prompt.dart';
import 'package:shinsoku/src/ui/desktop/screens/active_screen.dart';
import 'package:shinsoku/src/ui/desktop/screens/completed_screen.dart';
import 'package:shinsoku/src/ui/desktop/screens/detail_screen.dart';
import 'package:shinsoku/src/ui/desktop/screens/settings_screen.dart';
import 'package:shinsoku/src/ui/desktop/widgets/download_row.dart';
import 'package:shinsoku/src/ui/mobile/mobile_download_row.dart';
import 'package:shinsoku/src/ui/mobile/mobile_shell.dart';
import 'package:shinsoku/src/ui/widgets/list_tools.dart';
import 'package:shinsoku/src/ui/widgets/s_toggle.dart';
import 'package:shinsoku/src/ui/widgets/volt_slider.dart';

/// In-memory list; records calls instead of making them on the engine.
class _FakeDownloads extends DownloadsNotifier {
  _FakeDownloads(this.items);

  final List<DownloadItem> items;
  final List<String> resumed = [];
  final List<String> paused = [];
  final List<(String, String)> refreshed = [];
  final List<String?> awaited = [];
  final List<(String, bool)> scheduled = [];
  String? refuseWith;
  rust.LinkWait? wait;

  @override
  List<DownloadItem> build() => items;

  @override
  void resume(String id) => resumed.add(id);

  @override
  void pause(String id) => paused.add(id);

  int pausedAll = 0;
  int resumedAll = 0;

  @override
  void pauseAll() => pausedAll++;

  @override
  void resumeAll() => resumedAll++;

  @override
  Future<String?> refreshLink(String id, String url) async {
    refreshed.add((id, url));
    return refuseWith;
  }

  @override
  void awaitLink(String? id) => awaited.add(id);

  final List<String> removedCompleted = [];

  @override
  void removeCompleted(String id) {
    removedCompleted.add(id);
    completedDownloads.removeWhere((d) => d.id == id);
  }

  @override
  void setScheduled(String id, bool on) => scheduled.add((id, on));

  @override
  rust.LinkWait? linkWait() => wait;

  final List<List<String>> addedMany = [];
  final List<String> removed = [];

  @override
  void remove(String id) => removed.add(id);

  @override
  Future<void> addMany({
    required List<String> urls,
    required int connections,
    List<(String, String)> headers = const [],
    bool scheduled = false,
    PickedFolder? folder,
  }) async => addedMany.add(urls);
}

/// Update state fixed in place: no GitHub, no files.
class _FakeUpdate extends UpdateNotifier {
  _FakeUpdate(this.initial);

  final UpdateState initial;
  int checks = 0;

  @override
  UpdateState build() => initial;

  @override
  Future<void> check() async => checks++;

  int restarts = 0;
  int installs = 0;
  int pages = 0;

  @override
  Future<void> restartToUpdate() async => restarts++;

  @override
  Future<void> install() async => installs++;

  @override
  Future<void> openPage() async => pages++;
}

/// Settings in memory, never pushed to the engine or written to disk.
class _FakeSettings extends SettingsNotifier {
  _FakeSettings([this.initial = const AppSettings()]);

  final AppSettings initial;

  @override
  AppSettings build() => initial;

  @override
  void setActiveSort(ActiveSort order) => state = state.copyWith(activeSort: order);

  @override
  void setDoneSort(DoneSort order) => state = state.copyWith(doneSort: order);

  @override
  void setQuickAddKey(bool on) => state = state.copyWith(quickAddKey: on);
}

/// Records the folders Settings picks, without writing the settings file.
class _FolderSettings extends _FakeSettings {
  _FolderSettings(super.initial);

  final List<String> picked = [];

  @override
  void setDownloadDir(String path) {
    picked.add(path);
    state = state.copyWith(downloadDir: path);
  }

  @override
  void setDownloadFolder(PickedFolder? folder) => setDownloadDir(folder?.path ?? '');
}

/// Startup entry in memory; records what Settings asked for.
class _FakeAutostart implements AutostartService {
  bool on = false;
  final List<bool> set = [];

  @override
  bool get supported => true;

  @override
  bool isEnabled() => on;

  @override
  void setEnabled(bool v) {
    set.add(v);
    on = v;
  }
}

class _FakeCapture extends CaptureNotifier {
  _FakeCapture({required this.running, this.paired = const []});

  final bool running;
  final List<PairedBrowser> paired;
  final answers = <bool>[];

  @override
  CaptureState build() =>
      CaptureState(enabled: running, running: running, port: 7878, token: 't', paired: paired);

  @override
  Future<PairedBrowser?> answer({required bool allow}) async {
    answers.add(allow);
    return null;
  }

  @override
  Future<void> forget(PairedBrowser browser) async {
    state = state.copyWith(paired: [...state.paired.where((p) => p.key != browser.key)]);
  }
}

Future<void> _pumpRow(WidgetTester tester, _FakeDownloads downloads, {bool capture = false}) {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => downloads),
        captureProvider.overrideWith(() => _FakeCapture(running: capture)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: DownloadRow(id: 'a', onOpen: () {}),
        ),
      ),
    ),
  );
}

final _failed = DownloadItem(
  id: 'a',
  name: 'ubuntu.iso',
  host: 'releases.example.com',
  fileType: FileType.iso,
  totalBytes: 1000,
  downloadedBytes: 400,
  speedBps: 0,
  peakBps: 0,
  status: DownloadStatus.error,
  connections: 8,
  segments: const [SegmentInfo(index: 0, progress: 0.4)],
  speedHistory: List.filled(60, 0),
  addedAt: DateTime(2026),
  error: 'Connection lost; gave up after 10 attempts',
  retryCount: 10,
);

final _waiting = _failed.copyWith(status: DownloadStatus.queued, scheduled: true);

final _paused = _failed.copyWith(status: DownloadStatus.paused);

final _running = _failed.copyWith(status: DownloadStatus.downloading, speedBps: 2048);

/// A phone screen: 360 by 800 logical pixels.
void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Future<void> _pumpDetail(WidgetTester tester, _FakeDownloads downloads, DownloadItem item) async {
  tester.view.physicalSize = const Size(1400, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => downloads),
        settingsProvider.overrideWith(_FakeSettings.new),
        liveDownloadProvider.overrideWith((ref, id) => Stream.value(item)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DetailScreen(itemId: 'a', onBack: () {}),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

final _expired = _failed.copyWith(
  linkExpired: true,
  error: 'The download link has expired',
  referrer: 'https://files.example.com/ubuntu',
);

void main() {
  testWidgets('an expired link says so plainly and leads with getting a new one', (tester) async {
    await _pumpDetail(tester, _FakeDownloads([_expired]), _expired);

    expect(find.text('The download link expired'), findsOneWidget);
    expect(find.textContaining('carries on from 40%'), findsOneWidget);
    expect(find.text('Get a new link'), findsWidgets);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Refresh link'), findsNothing);
    expect(find.text('The download link has expired'), findsNothing);
  });

  testWidgets('an expired row says how to carry on', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads([_expired])),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: DownloadRow(id: 'a', onOpen: () {}),
          ),
        ),
      ),
    );

    expect(find.textContaining('Link expired — get a new one'), findsOneWidget);
    expect(find.byTooltip('Get a new link'), findsOneWidget);
  });

  testWidgets('a failed row shows why and offers Retry', (tester) async {
    final downloads = _FakeDownloads([_failed]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [downloadsProvider.overrideWith(() => downloads)],
        child: MaterialApp(
          home: Scaffold(
            body: DownloadRow(id: 'a', onOpen: () {}),
          ),
        ),
      ),
    );

    expect(find.textContaining('gave up after 10 attempts'), findsOneWidget);
    expect(find.byTooltip('Resume'), findsNothing);
    await tester.tap(find.byTooltip('Retry'));
    expect(downloads.resumed, ['a']);
  });

  testWidgets('a failed download detail shows the error and reconnects', (tester) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads([_failed])),
          liveDownloadProvider.overrideWith((ref, id) => Stream.value(_failed)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DetailScreen(itemId: 'a', onBack: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Connection lost; gave up after 10 attempts'), findsOneWidget);
    expect(find.text('Reconnects'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Resume'), findsNothing);
    expect(find.text('Refresh link'), findsOneWidget);
  });

  testWidgets('a refused link keeps the dialog open and says why', (tester) async {
    final downloads = _FakeDownloads([_failed])
      ..refuseWith = 'That link is a different file (2.0 GB; this download is 1000 B)';
    await _pumpRow(tester, downloads);

    await tester.tap(find.byTooltip('Refresh link'));
    await tester.pump();
    expect(find.textContaining('Turn on Browser integration'), findsOneWidget);

    const link = 'https://mirror.example.com/ubuntu.iso';
    await tester.enterText(find.byType(TextField), link);
    await tester.pump();
    await tester.tap(find.text('Refresh and resume'));
    await tester.pump();

    expect(downloads.refreshed, [('a', link)]);
    expect(find.text(downloads.refuseWith!), findsOneWidget);
    expect(find.text('Refresh and resume'), findsOneWidget);
    expect(downloads.awaited, isEmpty);
  });

  testWidgets('a link caught from the browser closes the dialog', (tester) async {
    final downloads = _FakeDownloads([_failed])..wait = const rust.LinkWait(id: 'a');
    await _pumpRow(tester, downloads, capture: true);

    // closing the dialog stops the wait
    await tester.tap(find.byTooltip('Refresh link'));
    await tester.pump();
    expect(downloads.awaited, ['a']);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(downloads.awaited, ['a', null]);

    await tester.tap(find.byTooltip('Refresh link'));
    await tester.pump();
    expect(find.text('Waiting for your browser…'), findsOneWidget);

    downloads.wait = const rust.LinkWait(id: 'a', error: 'Expected a file download, not a stream');
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('Expected a file download, not a stream'), findsOneWidget);

    downloads.wait = null;
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(find.text('Refresh and resume'), findsNothing);
    // the engine stopped waiting itself when it took the link
    expect(downloads.awaited, ['a', null, 'a']);
  });

  testWidgets('a scheduled row waits for off-peak hours and can start now', (tester) async {
    final downloads = _FakeDownloads([_waiting]);
    await _pumpRow(tester, downloads);

    expect(find.text('Off-peak'), findsOneWidget);
    expect(find.textContaining('waiting for off-peak hours'), findsOneWidget);
    expect(find.byTooltip('Resume'), findsNothing);
    await tester.tap(find.byTooltip('Start now'));
    expect(downloads.scheduled, [('a', false)]);
  });

  testWidgets('a waiting download detail shows its hours and starts now', (tester) async {
    final downloads = _FakeDownloads([_waiting]);
    await _pumpDetail(tester, downloads, _waiting);

    expect(find.text('Off-peak hours, 23:00–07:00'), findsOneWidget);
    expect(find.text('Resume'), findsNothing);
    expect(find.text('Unschedule'), findsNothing);
    await tester.tap(find.text('Start now'));
    expect(downloads.scheduled, [('a', false)]);
  });

  testWidgets('a paused download can be scheduled', (tester) async {
    final downloads = _FakeDownloads([_paused]);
    await _pumpDetail(tester, downloads, _paused);

    expect(find.text('Resume'), findsOneWidget);
    await tester.tap(find.text('Schedule'));
    expect(downloads.scheduled, [('a', true)]);
  });

  testWidgets('Settings turns starting at sign-in on and off', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final autostart = _FakeAutostart();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_FakeSettings.new),
          captureProvider.overrideWith(() => _FakeCapture(running: false)),
          autostartServiceProvider.overrideWithValue(autostart),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: SettingsScreen())),
        ),
      ),
    );

    final label = Platform.isWindows ? 'Start with Windows' : 'Start when you sign in';
    final toggle = find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
      matching: find.byType(SToggle),
    );
    expect(tester.widget<SToggle>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pump();
    expect(autostart.set, [true]);
    expect(tester.widget<SToggle>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pump();
    expect(autostart.set, [true, false]);
    expect(tester.widget<SToggle>(toggle).value, isFalse);
  });

  testWidgets('Settings turns the quick add key on and off, and says when it is taken', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = _FakeSettings();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => settings),
          quickAddSupportedProvider.overrideWithValue(true),
          quickAddKeyProvider.overrideWith(_TakenKey.new),
          captureProvider.overrideWith(() => _FakeCapture(running: false)),
          autostartServiceProvider.overrideWithValue(_FakeAutostart()),
          saveTargetProvider.overrideWith((ref) async => PickedFolder(path: '/downloads')),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: SettingsScreen())),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Quick add key'), findsOneWidget);
    expect(find.textContaining('Another app already uses Alt+Shift+D'), findsOneWidget);
    final toggle = find.descendant(
      of: find.ancestor(of: find.text('Quick add key'), matching: find.byType(Row)).first,
      matching: find.byType(SToggle),
    );
    await tester.tap(toggle);
    await tester.pump();
    expect(settings.state.quickAddKey, isFalse);
    expect(find.textContaining('Another app already uses'), findsNothing);
  });

  testWidgets('Settings switches the theme', (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_FakeSettings.new),
          captureProvider.overrideWith(() => _FakeCapture(running: false)),
          autostartServiceProvider.overrideWithValue(_FakeAutostart()),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: SettingsScreen())),
        ),
      ),
    );
    final settings = ProviderScope.containerOf(tester.element(find.byType(SettingsScreen)));
    Future<void> tapText(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pump();
    }

    expect(settings.read(settingsProvider).themeMode, ThemeMode.system);
    await tapText('Light');
    expect(settings.read(settingsProvider).themeMode, ThemeMode.light);
    expect(find.text('Pure black'), findsNothing); // dark mode only

    await tapText('Dark');
    expect(settings.read(settingsProvider).themeMode, ThemeMode.dark);
    final pureBlack = find.descendant(
      of: find.ancestor(of: find.text('Pure black'), matching: find.byType(Row)).first,
      matching: find.byType(SToggle),
    );
    await tester.tap(pureBlack);
    await tester.pump();
    expect(settings.read(settingsProvider).pureBlack, isTrue);
    // let the debounced save run out
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a stream row shows its size so far, then that it is being saved', (tester) async {
    const mb = 1024 * 1024;
    final stream = _running.copyWith(
      isHls: true,
      segmentTotal: 40,
      segmentDone: 10,
      downloadedBytes: 10 * mb,
      totalBytes: 40 * mb,
    );
    await _pumpRow(tester, _FakeDownloads([stream]));
    expect(find.text('${fmtBytes(10 * mb)} / ~${fmtBytes(40 * mb)}'), findsOneWidget);
    expect(find.textContaining('saving as MP4'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await _pumpRow(tester, _FakeDownloads([stream.copyWith(downloadedBytes: 40 * mb)]));
    expect(find.text('${fmtBytes(40 * mb)} / ${fmtBytes(40 * mb)}'), findsOneWidget);
    expect(find.textContaining('saving as MP4'), findsOneWidget);
  });

  testWidgets('a phone row shows progress and pauses', (tester) async {
    _phone(tester);
    final downloads = _FakeDownloads([_running]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [downloadsProvider.overrideWith(() => downloads)],
        child: MaterialApp(
          home: Scaffold(
            body: MobileDownloadRow(id: 'a', onOpen: () {}),
          ),
        ),
      ),
    );

    expect(find.text('ubuntu.iso'), findsOneWidget);
    expect(find.textContaining('40.0%'), findsOneWidget);
    await tester.tap(find.byTooltip('Pause'));
    expect(downloads.paused, ['a']);
  });

  testWidgets('a download page fits a phone', (tester) async {
    _phone(tester);
    // a long folder, which must wrap rather than overflow
    final item = _failed.copyWith(folder: '/storage/emulated/0/Download/Shinsoku');
    final downloads = _FakeDownloads([item]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => downloads),
          liveDownloadProvider.overrideWith((ref, id) => Stream.value(item)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: DetailScreen(itemId: 'a', onBack: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // a row that overflowed would have failed the test already
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Refresh link'), findsOneWidget);
    expect(find.text('/storage/emulated/0/Download/Shinsoku'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    expect(downloads.resumed, ['a']);
  });

  group('download folder in Settings', () {
    Future<_FolderSettings> pump(
      WidgetTester tester, {
      required String picked,
      String? using,
    }) async {
      tester.view.physicalSize = const Size(1400, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = _FolderSettings(AppSettings(downloadDir: picked));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => settings),
            captureProvider.overrideWith(() => _FakeCapture(running: false)),
            autostartServiceProvider.overrideWithValue(_FakeAutostart()),
            saveTargetProvider.overrideWith((ref) async => PickedFolder(path: using ?? picked)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SingleChildScrollView(child: SettingsScreen())),
          ),
        ),
      );
      await tester.pump();
      return settings;
    }

    testWidgets('shows the default with no way back to it', (tester) async {
      await pump(tester, picked: '', using: '/home/me/Downloads');
      expect(find.text('/home/me/Downloads'), findsOneWidget);
      expect(find.text('Change'), findsOneWidget);
      expect(find.text('Use default'), findsNothing);
    });

    testWidgets('shows a picked folder and goes back to the default', (tester) async {
      final settings = await pump(tester, picked: '/data/downloads');
      expect(find.text('/data/downloads'), findsOneWidget);
      await tester.tap(find.text('Use default'));
      expect(settings.picked, ['']);
    });

    testWidgets('says where downloads go when the picked folder is gone', (tester) async {
      await pump(tester, picked: '/media/usb/dl', using: '/home/me/Downloads');
      expect(
        find.text('Can’t open /media/usb/dl, so new downloads go to /home/me/Downloads.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('Settings fits a phone', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_FakeSettings.new),
          captureProvider.overrideWith(() => _FakeCapture(running: false)),
          autostartServiceProvider.overrideWithValue(_FakeAutostart()),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(padding: EdgeInsets.all(16), child: SettingsScreen()),
          ),
        ),
      ),
    );

    // sliders drop below their titles; toggles stay beside them
    final title = tester.getRect(find.text('Connections per download'));
    final slider = tester.getRect(find.text('8×'));
    expect(slider.top, greaterThan(title.bottom));
    final sortTitle = tester.getRect(find.text('Sort into category folders'));
    final sortDesc = tester.getRect(find.textContaining('subfolders of your download folder'));
    final sortToggle = tester.getRect(
      find
          .descendant(
            of: find
                .ancestor(of: find.text('Sort into category folders'), matching: find.byType(Row))
                .first,
            matching: find.byType(SToggle),
          )
          .first,
    );
    expect(sortToggle.left, greaterThan(sortTitle.left));
    expect(sortToggle.top, lessThan(sortDesc.bottom));
  });

  testWidgets('the phone shell moves between tabs and opens a download', (tester) async {
    _phone(tester);
    final downloads = _FakeDownloads([_running]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => downloads),
          settingsProvider.overrideWith(_FakeSettings.new),
          captureProvider.overrideWith(() => _FakeCapture(running: false)),
          autostartServiceProvider.overrideWithValue(_FakeAutostart()),
          saveTargetProvider.overrideWith((ref) async => PickedFolder(path: '/downloads')),
          liveDownloadProvider.overrideWith((ref, id) => Stream.value(_running)),
        ],
        child: const MaterialApp(home: MobileShell()),
      ),
    );

    expect(find.byType(ThroughputStrip), findsOneWidget);
    expect(find.text('Downloading  1'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Acceleration'), findsOneWidget);
    expect(find.bySemanticsLabel('Add a download'), findsNothing);

    await tester.tap(find.text('Downloading'));
    await tester.pump();
    await tester.tap(find.text('ubuntu.iso'));
    await tester.pumpAndSettle();
    expect(find.text('All downloads'), findsOneWidget);
    expect(find.text('Pause'), findsOneWidget);

    await tester.tap(find.text('All downloads'));
    await tester.pumpAndSettle();
    expect(find.byType(ThroughputStrip), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Update available')), findsNothing);
  });

  testWidgets('the phone header offers a newer release', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads([])),
          updateProvider.overrideWith(
            () => _FakeUpdate(
              const UpdateState(
                stage: UpdateStage.available,
                current: '0.1.0',
                version: '0.2.0',
                pageUrl: 'https://github.com/Purukitto/Shinsoku/releases/tag/v0.2.0',
              ),
            ),
          ),
        ],
        child: const MaterialApp(home: MobileShell()),
      ),
    );
    await tester.pump();

    expect(find.bySemanticsLabel('Update available, version 0.2.0'), findsOneWidget);
    expect(find.text('v0.2.0'), findsOneWidget);
  });

  testWidgets('a link shared from another app opens the Add dialog with it', (tester) async {
    _phone(tester);
    final shared = ['Ubuntu 24.04 — https://releases.ubuntu.com/24.04/ubuntu.iso'];
    _mockLinks(tester, take: () => shared.isEmpty ? null : shared.removeAt(0));
    await tester.pumpWidget(_phoneShell(_FakeDownloads([_running])));
    await tester.pump();
    await tester.pump();

    expect(find.text('New download'), findsOneWidget);
    expect(find.text('https://releases.ubuntu.com/24.04/ubuntu.iso'), findsOneWidget);
    expect(find.text('Link detected on your clipboard'), findsNothing);
    await tester.pump(const Duration(seconds: 1)); // lets the link probe run
  });

  testWidgets('a copied link is offered once, when Shinsoku comes back', (tester) async {
    _phone(tester);
    var stamp = 1;
    _mockLinks(tester, clip: () => {'stamp': stamp, 'text': true, 'noLink': false});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'Clipboard.getData') return {'text': 'https://example.com/a.zip'};
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(_phoneShell(_FakeDownloads([_running])));
    await tester.pump();

    expect(find.text('Link copied — download?'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Dismiss'));
    await tester.pump();
    expect(find.text('Link copied — download?'), findsNothing);

    // the same clip isn't offered again
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('Link copied — download?'), findsNothing);

    // a new one is, and opens the Add dialog with it
    stamp = 2;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.tap(find.text('Link copied — download?'));
    await tester.pump();
    expect(find.text('Link detected on your clipboard'), findsOneWidget);
    expect(find.text('https://example.com/a.zip'), findsWidgets);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a copied link waits while the clipboard monitor is off', (tester) async {
    _phone(tester);
    var asked = false;
    _mockLinks(
      tester,
      clip: () {
        asked = true;
        return {'stamp': 1, 'text': true, 'noLink': false};
      },
    );
    await tester.pumpWidget(
      _phoneShell(_FakeDownloads([_running]), settings: const AppSettings(clipboardMonitor: false)),
    );
    await tester.pump();

    expect(asked, isFalse);
    expect(find.text('Link copied — download?'), findsNothing);
  });

  testWidgets('Settings offers the extension for each browser, the default first', (tester) async {
    await _pumpCaptureSettings(tester, const [
      Browser(
        name: 'Zen',
        exe: 'zen',
        engine: BrowserEngine.gecko,
        scheme: 'about',
        isDefault: true,
      ),
      Browser(name: 'Edge', exe: 'msedge', engine: BrowserEngine.chromium, scheme: 'edge'),
    ]);

    final zen = find.text('Add to Zen');
    final edge = find.text('Add to Edge');
    expect(zen, findsOneWidget);
    expect(edge, findsOneWidget);
    expect(tester.getTopLeft(zen).dx, lessThan(tester.getTopLeft(edge).dx));
    expect(find.text('Release page'), findsNothing);
  }, skip: !isDesktop);

  testWidgets('Settings points to the release page with no browser to add to', (tester) async {
    await _pumpCaptureSettings(tester, const []);

    expect(find.textContaining('Add to'), findsNothing);
    expect(find.text('Release page'), findsOneWidget);
  }, skip: !isDesktop);

  testWidgets('Settings lists the browsers let in, and forgets one', (tester) async {
    await _pumpCaptureSettings(
      tester,
      const [],
      paired: [
        PairedBrowser(
          key: 'a3f91c${'0' * 58}',
          name: 'Zen',
          at: DateTime.now().millisecondsSinceEpoch,
        ),
      ],
    );

    expect(find.text('Browsers let in'), findsOneWidget);
    expect(find.textContaining('A3F-91C'), findsOneWidget);
    expect(find.textContaining('let in today'), findsOneWidget);
    // the pairing code is for an extension that can't ask, so it waits under Manual setup
    expect(find.text('Pairing code'), findsNothing);
    await tester.tap(find.text('Manual setup'));
    await tester.pump();
    expect(find.text('Pairing code'), findsOneWidget);

    await tester.tap(find.text('Forget'));
    await tester.pump();
    expect(find.text('Browsers let in'), findsNothing);
  }, skip: !isDesktop);

  testWidgets('a browser asking to be let in is let in from the prompt', (tester) async {
    final capture = _FakeCapture(running: true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          captureProvider.overrideWith(() => capture),
          capturePairAskProvider.overrideWith(
            (ref) => Stream.value(const rust.CapturePairAsk(browser: 'Zen', code: 'A3F-91C')),
          ),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const PairPrompt(browser: 'Zen', code: 'A3F-91C'),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Let Zen send downloads here?'), findsOneWidget);
    expect(find.text('A3F-91C'), findsOneWidget);
    await tester.tap(find.text('Let it in'));
    await tester.pumpAndSettle();
    expect(capture.answers, [true]);
    expect(find.text('Let Zen send downloads here?'), findsNothing);
  });

  testWidgets('the More menu on a finished download removes it from the list', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(completedDownloads.clear);
    completedDownloads
      ..clear()
      ..add(
        CompletedDownload(
          id: 'done',
          url: 'https://example.com/a.zip',
          name: 'a.zip',
          host: 'example.com',
          fileType: FileType.archive,
          totalBytes: 1024,
          avgSpeedBps: 512,
          completedAt: DateTime.now(),
        ),
      );
    final downloads = _FakeDownloads(const []);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [downloadsProvider.overrideWith(() => downloads)],
        child: const MaterialApp(home: Scaffold(body: CompletedScreen())),
      ),
    );

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Copy link'), findsOneWidget);
    expect(find.text('Download again'), findsOneWidget);

    await tester.tap(find.text('Remove from list'));
    await tester.pumpAndSettle();
    expect(downloads.removedCompleted, ['done']);
    expect(find.text('a.zip'), findsNothing);
  });

  testWidgets('Add starts at the connections set in Settings and can go past them', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    int? started;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(() => _FakeSettings(const AppSettings(maxConnections: 4))),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: AddDownloadModal(
              onStart:
                  ({
                    required url,
                    required connections,
                    required headers,
                    expectedChecksum,
                    required scheduled,
                    required saveAs,
                  }) => started = connections,
              onStartStream:
                  ({required url, required headers, title, required scheduled, required saveAs}) {},
            ),
          ),
        ),
      ),
    );

    final slider = tester.widget<VoltSlider>(find.byType(VoltSlider));
    expect(slider.value, 4);
    expect(slider.max, 16);
    expect(started, isNull);
  });

  group('Add saves', () {
    /// Opens the Add dialog on `link`, read as `a.zip`. A file named `a.zip`
    /// is already in the folder. Returns what Download now passed on.
    Future<List<rd.SaveAs>> openAdd(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final started = <rd.SaveAs>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(() => _FakeSettings()),
            saveTargetProvider.overrideWith((ref) async => PickedFolder(path: '/dl')),
            probeProvider.overrideWithValue(
              (url, _) async => rd.ProbeResult(
                filename: 'a.zip',
                totalBytes: BigInt.from(2048),
                resumable: true,
                host: 'example.com',
                fileType: 'archive',
              ),
            ),
            destinationProvider.overrideWithValue(
              ({required dir, required name, mimeType, required folderChosen}) async =>
                  rd.Destination(
                    folder: '$dir/Compressed',
                    filename: name,
                    taken: name == 'a.zip',
                    freeName: name == 'a.zip' ? 'a (1).zip' : name,
                  ),
            ),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AddDownloadModal(
                    onStart:
                        ({
                          required url,
                          required connections,
                          required headers,
                          expectedChecksum,
                          required scheduled,
                          required saveAs,
                        }) => started.add(saveAs),
                    onStartStream:
                        ({
                          required url,
                          required headers,
                          title,
                          required scheduled,
                          required saveAs,
                        }) {},
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'https://example.com/link');
      // the link is read, then where it lands
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      return started;
    }

    TextField nameField(WidgetTester tester) => tester.widget<TextField>(
      find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'File name'),
    );

    testWidgets('a taken name offers to keep both or replace', (tester) async {
      final started = await openAdd(tester);
      expect(nameField(tester).controller!.text, 'a.zip');
      expect(find.text('/dl/Compressed'), findsOneWidget);
      expect(find.text('A file with this name is already there'), findsOneWidget);
      expect(find.text('Saves this one as a (1).zip'), findsOneWidget);

      await tester.tap(find.text('Replace'));
      await tester.pump();
      expect(find.text('Replaces it once this one finishes'), findsOneWidget);
      await tester.tap(find.text('Download now'));
      await tester.pump();
      expect(started.single.filename, isNull);
      expect(started.single.folder, isNull);
      expect(started.single.onConflict, rd.NameConflict.overwrite);
    });

    testWidgets('a typed name is saved, and a free one needs no choice', (tester) async {
      final started = await openAdd(tester);
      await tester.enterText(
        find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'File name'),
        'b.zip',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('A file with this name is already there'), findsNothing);

      await tester.tap(find.text('Download now'));
      await tester.pump();
      expect(started.single.filename, 'b.zip');
      expect(started.single.onConflict, isNull);
    });
  });

  testWidgets('the phone searches the list and says when nothing matches', (tester) async {
    _phone(tester);
    final fedora = _paused.copyWith(id: 'b', name: 'fedora.iso', host: 'fedora.example.org');
    await tester.pumpWidget(_phoneShell(_FakeDownloads([_running, fedora])));
    await tester.pump();
    expect(find.text('ubuntu.iso'), findsOneWidget);
    expect(find.text('fedora.iso'), findsOneWidget);
    expect(find.text('Downloading  2'), findsOneWidget);

    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'FEDORA');
    await tester.pump();
    expect(find.text('ubuntu.iso'), findsNothing);
    expect(find.text('fedora.iso'), findsOneWidget);
    expect(find.textContaining('1 of 2'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'debian');
    await tester.pump();
    expect(find.text('Nothing matches “debian”'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    await tester.pump();
    expect(find.text('ubuntu.iso'), findsOneWidget);
    expect(find.text('fedora.iso'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);

    await tester.tap(find.byTooltip('Close search'));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('Search'), findsOneWidget);
  });

  testWidgets('Pause all and Resume all act on the whole list', (tester) async {
    _phone(tester);
    final downloads = _FakeDownloads([_running, _paused.copyWith(id: 'b')]);
    await tester.pumpWidget(_phoneShell(downloads));
    await tester.pump();

    // on a phone they wait behind the header's ⋯
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pause all'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Resume all'));
    await tester.pumpAndSettle();
    expect(downloads.pausedAll, 1);
    expect(downloads.resumedAll, 1);
  });

  testWidgets('Pause all and Resume all wait for something to act on', (tester) async {
    _phone(tester);
    // nothing running, and the only stopped one needs a new link
    final downloads = _FakeDownloads([_expired]);
    await tester.pumpWidget(_phoneShell(downloads));
    await tester.pump();

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pause all'));
    await tester.tap(find.text('Resume all'));
    await tester.pumpAndSettle();
    expect(downloads.pausedAll, 0);
    expect(downloads.resumedAll, 0);
  });

  testWidgets('the desktop list header sorts, and pauses everything', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final downloads = _FakeDownloads([
      _running.copyWith(name: 'b.iso'),
      _paused.copyWith(id: 'b', name: 'a.iso'),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => downloads),
          settingsProvider.overrideWith(_FakeSettings.new),
        ],
        child: MaterialApp(
          home: Scaffold(body: ActiveScreen(onOpenDetail: (_) {})),
        ),
      ),
    );
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(top('b.iso'), lessThan(top('a.iso'))); // running first

    await tester.tap(find.text('By status'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('By name'));
    await tester.pumpAndSettle();
    expect(top('a.iso'), lessThan(top('b.iso')));
    final container = ProviderScope.containerOf(tester.element(find.byType(ActiveScreen)));
    expect(container.read(settingsProvider).activeSort, ActiveSort.name);

    container.read(listFilterProvider.notifier).setSearch('b.iso');
    await tester.pump();
    expect(find.text('a.iso'), findsNothing);
    expect(find.textContaining('1 of 2'), findsOneWidget);

    await tester.tap(find.text('Pause all'));
    expect(downloads.pausedAll, 1);
  });

  testWidgets('Completed sorts, and shows one kind of file on a phone', (tester) async {
    _phone(tester);
    addTearDown(completedDownloads.clear);
    CompletedDownload done(String id, String name, FileType type, int day) => CompletedDownload(
      id: id,
      name: name,
      host: 'example.com',
      fileType: type,
      totalBytes: 1024,
      avgSpeedBps: 512,
      completedAt: DateTime(2026, 12, day),
    );
    completedDownloads
      ..clear()
      ..addAll([
        done('1', 'c-movie.mp4', FileType.video, 3),
        done('2', 'b-backup.zip', FileType.archive, 2),
        done('3', 'a-setup.exe', FileType.app, 1),
      ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads(const [])),
          settingsProvider.overrideWith(_FakeSettings.new),
        ],
        child: const MaterialApp(home: Scaffold(body: CompletedScreen())),
      ),
    );
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(top('c-movie.mp4'), lessThan(top('a-setup.exe'))); // newest first

    await tester.tap(find.byTooltip('Sort: Newest first'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('By name'));
    await tester.pumpAndSettle();
    expect(top('a-setup.exe'), lessThan(top('b-backup.zip')));
    expect(top('b-backup.zip'), lessThan(top('c-movie.mp4')));

    await tester.tap(find.byTooltip('Show one kind of file'));
    await tester.pumpAndSettle();
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Images'), findsNothing); // none of those
    await tester.tap(find.text('Archives'));
    await tester.pumpAndSettle();
    expect(find.text('b-backup.zip'), findsOneWidget);
    expect(find.text('c-movie.mp4'), findsNothing);
    expect(find.text('Archives  1 of 3'), findsOneWidget);

    await tester.tap(find.byTooltip('Showing Archives'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Every kind'));
    await tester.pumpAndSettle();
    expect(find.text('c-movie.mp4'), findsOneWidget);
  });

  testWidgets('the state chips on a phone show one state at a time', (tester) async {
    _phone(tester);
    final fedora = _paused.copyWith(id: 'b', name: 'fedora.iso');
    await tester.pumpWidget(_phoneShell(_FakeDownloads([_running, fedora])));
    await tester.pump();
    expect(find.text('ubuntu.iso'), findsOneWidget);
    // sorted by status: a header over each state, under the chips
    expect(find.byType(SectionHead), findsNWidgets(2));

    await tester.tap(find.text('Paused').first);
    await tester.pump();
    expect(find.text('ubuntu.iso'), findsNothing);
    expect(find.text('fedora.iso'), findsOneWidget);
    expect(find.text('Paused  1 of 2'), findsOneWidget);
    // one state: no header
    expect(find.byType(SectionHead), findsNothing);

    await tester.tap(find.text('All'));
    await tester.pump();
    expect(find.text('ubuntu.iso'), findsOneWidget);
  });

  testWidgets('a desktop row opens the download beside the list', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final opened = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads([_running])),
          settingsProvider.overrideWith(_FakeSettings.new),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ActiveScreen(onOpenDetail: opened.add, selectedId: 'a'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ubuntu.iso'));
    expect(opened, ['a']);
  });

  testWidgets('the pane beside the list closes', (tester) async {
    tester.view.physicalSize = const Size(320, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var closed = false;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads([_running])),
          liveDownloadProvider.overrideWith((ref, id) => Stream.value(_running)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: DetailScreen(itemId: 'a', pane: true, onBack: () => closed = true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // a narrow pane, and nothing overflowed
    expect(find.text('All downloads'), findsNothing);
    expect(find.text('Pause'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    expect(closed, isTrue);
  });

  testWidgets('Completed shows checksums and groups by day', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(completedDownloads.clear);
    CompletedDownload done(String id, String name, DateTime at, {bool? ok, String? sum}) =>
        CompletedDownload(
          id: id,
          name: name,
          host: 'example.com',
          fileType: FileType.archive,
          totalBytes: 1024,
          avgSpeedBps: 512,
          completedAt: at,
          checksum: sum,
          checksumVerified: ok,
        );
    completedDownloads
      ..clear()
      ..addAll([
        done('1', 'new.zip', DateTime.now(), ok: true, sum: 'ab' * 32),
        done('2', 'old.zip', DateTime.now().subtract(const Duration(days: 30)), sum: 'cd' * 32),
      ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads(const [])),
          settingsProvider.overrideWith(_FakeSettings.new),
        ],
        child: const MaterialApp(home: Scaffold(body: CompletedScreen())),
      ),
    );

    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Earlier'), findsOneWidget);
    expect(find.text('Verified'), findsOneWidget);
    expect(find.text('cdcd…cdcd'), findsOneWidget);
  });

  Future<_FakeUpdate> pumpUpdates(WidgetTester tester, UpdateState state) async {
    tester.view.physicalSize = const Size(1000, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final update = _FakeUpdate(state);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(_FakeSettings.new),
          captureProvider.overrideWith(() => _FakeCapture(running: false)),
          autostartServiceProvider.overrideWithValue(_FakeAutostart()),
          updateProvider.overrideWith(() => update),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(child: SettingsScreen())),
        ),
      ),
    );
    return update;
  }

  testWidgets('Settings offers a downloaded update first, with what changed', (tester) async {
    final update = await pumpUpdates(
      tester,
      const UpdateState(
        stage: UpdateStage.ready,
        current: '0.5.0',
        version: '0.6.0',
        canInstall: true,
        notes: '### Added\n\n- **Updates** go in when Shinsoku restarts.',
      ),
    );

    expect(find.text('Version 0.6.0 is ready: it goes in when Shinsoku restarts'), findsOneWidget);
    expect(find.text('What’s new in 0.6.0'), findsOneWidget);
    expect(find.text('Updates go in when Shinsoku restarts.'), findsOneWidget);
    // above the other cards
    expect(
      tester.getTopLeft(find.text('Updates')).dy,
      lessThan(tester.getTopLeft(find.text('Acceleration')).dy),
    );
    await tester.tap(find.text('Restart to update'));
    expect(update.restarts, 1);
  });

  testWidgets('Settings links to a release this copy can’t install', (tester) async {
    final update = await pumpUpdates(
      tester,
      const UpdateState(
        stage: UpdateStage.available,
        current: '0.5.0',
        version: '0.6.0',
        pageUrl: 'https://github.com/Purukitto/Shinsoku/releases/tag/v0.6.0',
      ),
    );

    expect(find.text('Version 0.6.0 is out; get it from its release page'), findsOneWidget);
    expect(find.textContaining('can’t update itself'), findsOneWidget);
    await tester.tap(find.text('Release page'));
    expect(update.pages, 1);
  });

  testWidgets('Settings checks again when asked', (tester) async {
    final update = await pumpUpdates(
      tester,
      UpdateState(stage: UpdateStage.upToDate, current: '0.5.0', checkedAt: DateTime.now()),
    );
    expect(find.text('Up to date · checked just now'), findsOneWidget);
    await tester.tap(find.text('Check now'));
    expect(update.checks, 1);
  });

  testWidgets('the phone header installs a downloaded update', (tester) async {
    _phone(tester);
    final update = _FakeUpdate(
      const UpdateState(stage: UpdateStage.ready, version: '0.6.0', canInstall: true),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(() => _FakeDownloads([])),
          updateProvider.overrideWith(() => update),
        ],
        child: const MaterialApp(home: MobileShell()),
      ),
    );
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Install version 0.6.0'));
    expect(update.installs, 1);
  });

  testWidgets('a link typed into the phone search is offered for download', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_phoneShell(_FakeDownloads([_running])));
    await tester.pump();
    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'https://e.com/ep[1-3].mp4');
    await tester.pump();
    expect(find.text('Download 3 files'), findsOneWidget);
    await tester.tap(find.text('Download 3 files'));
    await tester.pumpAndSettle();
    expect(find.byType(AddManyModal), findsOneWidget);
    expect(find.text('3 links'), findsOneWidget);
  });

  testWidgets('a long press on a phone row lists every action', (tester) async {
    _phone(tester);
    final downloads = _FakeDownloads([_running]);
    await tester.pumpWidget(_phoneShell(downloads));
    await tester.pump();
    await tester.longPress(find.text('ubuntu.iso'));
    await tester.pumpAndSettle();
    expect(find.text('Copy link'), findsOneWidget);
    expect(find.text('Remove'), findsOneWidget);
    await tester.tap(find.text('Pause').last);
    await tester.pumpAndSettle();
    expect(downloads.paused, ['a']);
  });

  group('Keys on desktop', () {
    /// The whole window over fakes, with the native channels answered.
    Future<_FakeDownloads> pumpWindow(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final name in [
        'window_manager',
        'tray_manager',
        'shinsoku/notices',
        'shinsoku/instance',
      ]) {
        final channel = MethodChannel(name);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method.startsWith('is') ? false : null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
        );
      }
      final downloads = _FakeDownloads([
        _running.copyWith(id: 'a', name: 'first.iso'),
        _paused.copyWith(id: 'b', name: 'second.zip'),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            downloadsProvider.overrideWith(() => downloads),
            settingsProvider.overrideWith(() => _FakeSettings()),
            captureProvider.overrideWith(() => _FakeCapture(running: false)),
            capturePairAskProvider.overrideWith((ref) => Stream.value(null)),
            updateProvider.overrideWith(() => _FakeUpdate(const UpdateState())),
            appVersionProvider.overrideWith((ref) async => '0.0.0'),
            saveTargetProvider.overrideWith((ref) async => PickedFolder(path: '/downloads')),
            diskSpaceProvider.overrideWith((ref) => Stream.value(null)),
            liveDownloadProvider.overrideWith(
              (ref, id) => Stream.value(ref.watch(downloadItemProvider(id))),
            ),
            probeProvider.overrideWithValue(
              (url, _) async => rd.ProbeResult(
                filename: 'a.zip',
                totalBytes: BigInt.from(2048),
                resumable: true,
                host: 'example.com',
                fileType: 'archive',
              ),
            ),
            destinationProvider.overrideWithValue(
              ({required dir, required name, mimeType, required folderChosen}) async =>
                  rd.Destination(folder: dir, filename: name, taken: false, freeName: name),
            ),
          ],
          child: const MaterialApp(home: DesktopShell()),
        ),
      );
      await tester.pump();
      return downloads;
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key, {bool ctrl = false}) async {
      if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    testWidgets('arrows pick a download, Enter does its main action', (tester) async {
      final downloads = await pumpWindow(tester);
      expect(find.text('Actions'), findsNothing);

      await press(tester, LogicalKeyboardKey.arrowDown);
      // the pane opens on it, and the bar says what Enter and Ctrl K do
      expect(find.byType(DetailScreen), findsOneWidget);
      expect(find.text('Pause'), findsWidgets);
      expect(find.text('Actions'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      expect(downloads.paused, ['a']);

      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(find.text('Resume'), findsWidgets);
      await press(tester, LogicalKeyboardKey.enter);
      expect(downloads.resumed, ['b']);

      await press(tester, LogicalKeyboardKey.escape);
      expect(find.byType(DetailScreen), findsNothing);
      expect(find.text('Actions'), findsNothing);
    });

    testWidgets('Ctrl K lists every action, and narrows them as you type', (tester) async {
      final downloads = await pumpWindow(tester);
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.keyK, ctrl: true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Search actions…'), findsOneWidget);
      // (the pane behind has its own Copy link and Remove, so these are the panel's)
      expect(find.text('Run in off-peak hours'), findsOneWidget);
      expect(find.text('Show in folder'), findsWidgets);

      await tester.enterText(find.byType(TextField).last, 'rem');
      await tester.pump();
      expect(find.text('Run in off-peak hours'), findsNothing);
      // typed: Ctrl Del is the field's, not Remove's
      await press(tester, LogicalKeyboardKey.delete, ctrl: true);
      expect(downloads.removed, isEmpty);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(downloads.removed, ['a']);
      expect(find.text('Search actions…'), findsNothing);
    });

    testWidgets('the search box runs a command', (tester) async {
      final downloads = await pumpWindow(tester);
      await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
      await tester.enterText(find.byType(TextField).first, 'pau');
      await tester.pump();
      expect(find.text('Pause all'), findsNWidgets(2)); // the page's button, and the offer
      await press(tester, LogicalKeyboardKey.enter);
      expect(downloads.pausedAll, 1);
      expect(tester.widget<TextField>(find.byType(TextField).first).controller!.text, isEmpty);
    });

    testWidgets('a link pasted into the search box downloads on Enter', (tester) async {
      await pumpWindow(tester);
      await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
      await tester.enterText(find.byType(TextField).first, 'https://example.com/a.zip');
      await tester.pump();
      expect(find.text('Download this link'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('New download'), findsOneWidget);
      expect(find.text('https://example.com/a.zip'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('the quick add key opens Add with the copied link', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.getData') return {'text': 'https://example.com/a.zip'};
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pumpWindow(tester);
      expect(TrayService.instance.onQuickAdd, isNotNull);
      TrayService.instance.onQuickAdd!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('New download'), findsOneWidget);
      expect(find.text('Link detected on your clipboard'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets("an action's own keys work on the selected download", (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final downloads = await pumpWindow(tester);
      await press(tester, LogicalKeyboardKey.arrowDown);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(copied, _running.url);
      // said in the status bar
      expect(find.text('Link copied'), findsOneWidget);

      await press(tester, LogicalKeyboardKey.keyT, ctrl: true);
      expect(downloads.scheduled, [('a', true)]);

      // not while typing in the search box
      await press(tester, LogicalKeyboardKey.keyF, ctrl: true);
      await tester.enterText(find.byType(TextField).first, 'first');
      await press(tester, LogicalKeyboardKey.delete, ctrl: true);
      expect(downloads.removed, isEmpty);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('Several links', () {
    /// Opens the dialog for several links, starting with [text]. Returns what
    /// its start button passed on.
    Future<List<({List<String> urls, int connections, bool scheduled})>> openMany(
      WidgetTester tester, {
      String text = '',
    }) async {
      tester.view.physicalSize = const Size(1400, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final started = <({List<String> urls, int connections, bool scheduled})>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsProvider.overrideWith(
              () => _FakeSettings(const AppSettings(maxConnections: 6)),
            ),
            saveTargetProvider.overrideWith((ref) async => PickedFolder(path: '/dl')),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AddManyModal(
                    initialText: text,
                    onStart:
                        ({
                          required urls,
                          required connections,
                          required headers,
                          required scheduled,
                          folder,
                        }) => started.add((
                          urls: urls,
                          connections: connections,
                          scheduled: scheduled,
                        )),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      return started;
    }

    testWidgets('lists the links in what is typed, a series spelled out', (tester) async {
      final started = await openMany(tester);
      expect(find.text('No links yet'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField),
        'https://e.com/p[1-3].jpg\nsee https://e.com/clip.m3u8, and https://e.com/p2.jpg',
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('4 links · 1 repeated'), findsOneWidget);
      expect(find.text('p1.jpg'), findsOneWidget);
      expect(find.text('clip.mp4'), findsOneWidget);
      expect(find.text('Stream'), findsOneWidget);

      await tester.tap(find.byTooltip('Leave out').first);
      await tester.pump();
      expect(find.text('3 links · 1 repeated · 1 left out'), findsOneWidget);
      expect(find.text('p1.jpg'), findsNothing);
      await tester.tap(find.text('Put back'));
      await tester.pump();
      expect(find.text('p1.jpg'), findsOneWidget);

      await tester.tap(find.text('Download 4 files'));
      await tester.pump();
      expect(started.single.urls, [
        'https://e.com/p1.jpg',
        'https://e.com/p2.jpg',
        'https://e.com/p3.jpg',
        'https://e.com/clip.m3u8',
      ]);
      expect(started.single.connections, 6);
      expect(started.single.scheduled, isFalse);
      await tester.pumpAndSettle();
      expect(find.byType(AddManyModal), findsNothing);
    });

    testWidgets('takes the links on the clipboard, one per line', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.getData') {
          return {'text': 'Mirrors: https://a.e.com/x.iso (fast) and <https://b.e.com/x.iso>.'};
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final started = await openMany(tester, text: 'https://e.com/a.zip');
      await tester.tap(find.text('Paste links'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(
        field.controller!.text,
        'https://e.com/a.zip\nhttps://a.e.com/x.iso\nhttps://b.e.com/x.iso\n',
      );
      expect(find.text('2 links from the clipboard'), findsOneWidget);
      // two files called x.iso are both kept
      expect(find.textContaining('Files with the same name are all kept'), findsOneWidget);

      await tester.tap(find.byType(SToggle));
      await tester.pump();
      await tester.tap(find.text('Schedule 3 downloads'));
      await tester.pump();
      expect(started.single.scheduled, isTrue);
    });

    testWidgets('a long series stops at the most one batch takes', (tester) async {
      await openMany(tester, text: 'https://e.com/[1-5000].jpg');
      expect(find.text('1,000 links'), findsOneWidget);
      expect(find.text('Download 1,000 files'), findsOneWidget);
      expect(find.textContaining('Takes the first 1,000'), findsOneWidget);
    });

    testWidgets('the Add dialog hands several links on', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final handed = <String>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [settingsProvider.overrideWith(() => _FakeSettings())],
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AddDownloadModal(
                    onStart:
                        ({
                          required url,
                          required connections,
                          required headers,
                          expectedChecksum,
                          required scheduled,
                          required saveAs,
                        }) {},
                    onStartStream:
                        ({
                          required url,
                          required headers,
                          title,
                          required scheduled,
                          required saveAs,
                        }) {},
                    onSeveral: handed.add,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();

      // a series typed where one link goes
      await tester.enterText(find.byType(TextField).first, 'https://e.com/ep[1-12].mp4');
      await tester.pump();
      expect(find.text('12 links in this text'), findsOneWidget);
      await tester.tap(find.text('Add them all'));
      await tester.pumpAndSettle();
      expect(handed, ['https://e.com/ep[1-12].mp4']);
      expect(find.byType(AddDownloadModal), findsNothing);

      // or straight from the header
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.tap(find.text('Several links'));
      await tester.pumpAndSettle();
      expect(handed, ['https://e.com/ep[1-12].mp4', '']);
    });

    testWidgets('a shared list of links opens them together', (tester) async {
      _phone(tester);
      final shared = ['Parts:\nhttps://e.com/a.part1.rar\nhttps://e.com/a.part2.rar'];
      _mockLinks(tester, take: () => shared.isEmpty ? null : shared.removeAt(0));
      final downloads = _FakeDownloads([_running]);
      await tester.pumpWidget(_phoneShell(downloads));
      await tester.pump();
      await tester.pump();

      expect(find.text('Several links'), findsOneWidget);
      expect(find.text('2 links'), findsOneWidget);
      await tester.ensureVisible(find.text('Download 2 files'));
      await tester.tap(find.text('Download 2 files'));
      await tester.pump();
      expect(downloads.addedMany, [
        ['https://e.com/a.part1.rar', 'https://e.com/a.part2.rar'],
      ]);
    });
  });
}

Future<void> _pumpCaptureSettings(
  WidgetTester tester,
  List<Browser> browsers, {
  List<PairedBrowser> paired = const [],
}) async {
  tester.view.physicalSize = const Size(1000, 2600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsProvider.overrideWith(_FakeSettings.new),
        captureProvider.overrideWith(() => _FakeCapture(running: true, paired: paired)),
        captureStatusProvider.overrideWith(
          (ref) => Stream.value(
            const rust.CaptureStatus(running: true, port: 7878, lastSeenMs: 0, captures: 0),
          ),
        ),
        browsersProvider.overrideWithValue(browsers),
        autostartServiceProvider.overrideWithValue(_FakeAutostart()),
        saveTargetProvider.overrideWith((ref) async => PickedFolder(path: '/downloads')),
      ],
      child: const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: SettingsScreen())),
      ),
    ),
  );
  await tester.pump();
}

/// The phone shell over fakes, as on a phone.
Widget _phoneShell(_FakeDownloads downloads, {AppSettings settings = const AppSettings()}) =>
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => downloads),
        settingsProvider.overrideWith(() => _FakeSettings(settings)),
        captureProvider.overrideWith(() => _FakeCapture(running: false)),
        autostartServiceProvider.overrideWithValue(_FakeAutostart()),
        saveTargetProvider.overrideWith((ref) async => PickedFolder(path: '/downloads')),
        updateProvider.overrideWith(() => _FakeUpdate(const UpdateState())),
      ],
      child: const MaterialApp(home: MobileShell()),
    );

/// Answers `MainActivity`'s side of the links channel.
void _mockLinks(
  WidgetTester tester, {
  String? Function()? take,
  Map<String, Object>? Function()? clip,
}) {
  const channel = MethodChannel('shinsoku/links');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
    return switch (call.method) {
      'take' => take?.call(),
      'clip' => clip?.call(),
      _ => null,
    };
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
}

/// The quick add key, held by another app.
class _TakenKey extends QuickAddKeyNotifier {
  @override
  bool? build() => false;
}
