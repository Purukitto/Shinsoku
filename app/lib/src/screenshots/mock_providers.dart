// Riverpod overrides that swap every engine-backed provider for the frozen mock
// dataset. Applied only by lib/main_screenshots.dart. Each notifier overrides
// `build()` so the Rust engine is never touched, and the mutators stay in-memory
// so a stray click during capture can't hit the engine or write the shared
// settings/capture JSON files.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../models/download_item.dart';
import '../models/list_query.dart';
import '../providers/autostart_provider.dart';
import '../providers/capture_provider.dart';
import '../providers/downloads_provider.dart';
import '../providers/quick_add_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/version_provider.dart';
import '../rust/api.dart' as rust;
import '../rust/engine/download.dart' as rd;
import '../services/autostart_service.dart';
import '../services/settings_service.dart';
import '../services/storage_service.dart';
import 'mock_data.dart';

class _MockDownloads extends DownloadsNotifier {
  @override
  List<DownloadItem> build() => List<DownloadItem>.of(mockDownloads);

  void _patch(String id, DownloadStatus s, {bool zeroSpeed = false}) {
    final i = state.indexWhere((d) => d.id == id);
    if (i < 0) return;
    final next = [...state];
    next[i] = state[i].copyWith(status: s, speedBps: zeroSpeed ? 0 : state[i].speedBps);
    state = next;
  }

  @override
  void pause(String id) => _patch(id, DownloadStatus.paused, zeroSpeed: true);

  @override
  void resume(String id) => _patch(id, DownloadStatus.downloading);

  @override
  void remove(String id) => state = state.where((d) => d.id != id).toList();

  @override
  void pauseAll() => state = [
    for (final d in state)
      d.status == DownloadStatus.downloading || d.status == DownloadStatus.queued
          ? d.copyWith(status: DownloadStatus.paused, speedBps: 0)
          : d,
  ];

  @override
  void resumeAll() => state = [
    for (final d in state)
      d.status == DownloadStatus.paused || (d.status == DownloadStatus.error && !d.linkExpired)
          ? d.copyWith(status: DownloadStatus.downloading)
          : d,
  ];

  @override
  Future<void> add({
    required String url,
    required int connections,
    List<(String, String)> headers = const [],
    String? expectedChecksum,
    bool scheduled = false,
    rd.SaveAs saveAs = const rd.SaveAs(),
  }) async {}

  @override
  Future<void> addStream({
    required String url,
    List<(String, String)> headers = const [],
    String? title,
    bool scheduled = false,
    rd.SaveAs saveAs = const rd.SaveAs(),
  }) async {}

  @override
  void setScheduled(String id, bool on) {
    final i = state.indexWhere((d) => d.id == id);
    if (i < 0) return;
    state = [...state]..[i] = state[i].copyWith(scheduled: on);
  }

  @override
  void setRunning(bool running) {}
}

class _MockGlobalSpeed extends GlobalSpeedNotifier {
  @override
  List<int> build() => mockGlobalSpeed;

  @override
  void setRunning(bool running) {}
}

class _MockSettings extends SettingsNotifier {
  @override
  AppSettings build() => mockSettings;

  // All setters stay in-memory: no engine push, no disk write (the screenshot
  // app shares the real app's settings.json — never clobber it).
  @override
  void setMaxConnections(int n) => state = state.copyWith(maxConnections: n);
  @override
  void setMaxSimultaneous(int n) => state = state.copyWith(maxSimultaneous: n);
  @override
  void setDownloadLimitMbps(int mbps) => state = state.copyWith(downloadLimitMbps: mbps);
  @override
  void setCategorize(bool on) => state = state.copyWith(categorize: on);
  @override
  void setNameConflict(rd.NameConflict rule) => state = state.copyWith(nameConflict: rule);
  @override
  void setClipboardMonitor(bool on) => state = state.copyWith(clipboardMonitor: on);
  @override
  void setUploadCap(bool on) => state = state.copyWith(uploadCap: on);
  @override
  void setUploadLimitMbps(int mbps) => state = state.copyWith(uploadLimitMbps: mbps);
  @override
  void setOffPeakFullSpeed(bool on) => state = state.copyWith(offPeakFullSpeed: on);
  @override
  void setOffPeakWindow(int startMin, int endMin) =>
      state = state.copyWith(offPeakStartMin: startMin, offPeakEndMin: endMin);
  @override
  void setOffPeakDays(int days) => state = state.copyWith(offPeakDays: days);
  @override
  void setActiveSort(ActiveSort order) => state = state.copyWith(activeSort: order);
  @override
  void setDoneSort(DoneSort order) => state = state.copyWith(doneSort: order);
  @override
  void setAutoUpdate(bool on) => state = state.copyWith(autoUpdate: on);
}

/// Startup entry kept in memory, never written to the system.
class _MockAutostart implements AutostartService {
  bool _on = false;

  @override
  bool get supported => true;

  @override
  bool isEnabled() => _on;

  @override
  void setEnabled(bool on) => _on = on;
}

class _MockCapture extends CaptureNotifier {
  @override
  CaptureState build() => mockCapture;

  @override
  Future<void> setEnabled(bool on) async => state = state.copyWith(enabled: on);
}

/// Up to date, and never looking: the real one clears downloaded updates and
/// notes the version that ran as it starts.
class _MockUpdate extends UpdateNotifier {
  @override
  UpdateState build() {
    ref.listen(appVersionProvider, (_, v) {
      if (v case AsyncData(:final value)) state = state.copyWith(current: value);
    });
    return const UpdateState(stage: UpdateStage.upToDate, canInstall: true);
  }

  @override
  Future<void> check() async {}
  @override
  Future<void> download() async {}
  @override
  Future<void> restartToUpdate() async {}
  @override
  Future<void> install() async {}
}

/// Shown as held without taking the key from the installed app.
class _MockQuickAddKey extends QuickAddKeyNotifier {
  @override
  bool? build() => ref.watch(settingsProvider.select((s) => s.quickAddKey)) ? true : null;
}

/// Drop-in for `ProviderScope(overrides: ...)` in the screenshot entry point.
final List<Override> screenshotOverrides = screenshotOverridesWith();

/// The same with another updater, as a provider can be overridden only once.
List<Override> screenshotOverridesWith({UpdateNotifier Function() update = _MockUpdate.new}) => [
  downloadsProvider.overrideWith(_MockDownloads.new),
  globalSpeedHistoryProvider.overrideWith(_MockGlobalSpeed.new),
  settingsProvider.overrideWith(_MockSettings.new),
  captureProvider.overrideWith(_MockCapture.new),
  updateProvider.overrideWith(update),
  quickAddKeyProvider.overrideWith(_MockQuickAddKey.new),
  browsersProvider.overrideWithValue(mockBrowsers),
  autostartServiceProvider.overrideWithValue(_MockAutostart()),
  // Detail screen's live poll — track the (mock) list instead of the engine.
  liveDownloadProvider.overrideWith(
    (ref, id) => Stream<DownloadItem?>.value(ref.watch(downloadItemProvider(id))),
  ),
  captureStatusProvider.overrideWith((ref) => Stream.value(mockCaptureStatus)),
  // a made-up folder, so no capture shows this machine's own
  saveTargetProvider.overrideWith((ref) async => PickedFolder(path: r'D:\Downloads')),
  destinationProvider.overrideWithValue(
    ({required dir, required name, mimeType, required folderChosen}) async => rd.Destination(
      folder: folderChosen ? dir : '$dir\\${_categoryOf(name)}',
      filename: name,
      taken: false,
      freeName: name,
    ),
  ),
  // the sidebar's storage card, without asking the real drive
  diskSpaceProvider.overrideWith(
    (ref) => Stream.value(
      rust.DiskSpace(freeBytes: BigInt.from(248 * _gib), totalBytes: BigInt.from(652 * _gib)),
    ),
  ),
];

const _gib = 1024 * 1024 * 1024;

/// The category subfolder the engine would pick, for the common kinds.
String _categoryOf(String name) => switch (name.split('.').last.toLowerCase()) {
  'mp4' || 'mkv' || 'webm' || 'ts' => 'Videos',
  'mp3' || 'flac' || 'm4a' => 'Music',
  'jpg' || 'png' || 'webp' => 'Images',
  'pdf' || 'docx' || 'epub' => 'Documents',
  'exe' || 'msi' || 'iso' || 'apk' => 'Programs',
  'zip' || '7z' || 'rar' => 'Compressed',
  _ => 'Other',
};
