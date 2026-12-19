import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import '../models/list_query.dart';
import '../rust/api.dart' as rust;
import '../rust/engine/download.dart' show NameConflict;
import '../services/settings_service.dart';
import '../services/storage_service.dart';
import 'downloads_provider.dart';

const _bytesPerMb = 1024 * 1024;

/// Holds [AppSettings], pushes engine-side values into the Rust core, and
/// persists changes. Engine writes are immediate (cheap atomics); the disk write
/// is debounced so dragging a slider doesn't thrash the file.
class SettingsNotifier extends Notifier<AppSettings> {
  /// [loaded] is what launch already read from disk, so the first frame has the
  /// right theme; without it, settings load after the first frame.
  SettingsNotifier([this._loaded]);

  final AppSettings? _loaded;
  Timer? _saveDebounce;

  @override
  AppSettings build() {
    ref.onDispose(() => _saveDebounce?.cancel());
    final loaded = _loaded;
    if (loaded != null) {
      _applyAll(loaded);
      return loaded;
    }
    Future.microtask(_init);
    return const AppSettings();
  }

  Future<void> _init() async {
    final s = await SettingsService.load();
    state = s;
    _applyAll(s);
  }

  rust.ShinsokuEngine get _engine => ref.read(engineProvider);

  /// Push every engine-applied setting into the core (startup sync).
  void _applyAll(AppSettings s) {
    final e = _engine;
    rust.setMaxConnections(engine: e, n: s.maxConnections);
    rust.setMaxSimultaneous(engine: e, n: s.maxSimultaneous);
    rust.setSpeedLimitBps(engine: e, bps: BigInt.from(s.downloadLimitMbps * _bytesPerMb));
    rust.setCategorize(engine: e, on_: s.categorize);
    rust.setNameConflict(engine: e, rule: s.nameConflict);
    _pushOffPeak(s);
  }

  void _pushOffPeak(AppSettings s) => rust.setOffPeak(
    engine: _engine,
    fullSpeed: s.offPeakFullSpeed,
    startMin: s.offPeakStartMin,
    endMin: s.offPeakEndMin,
    days: s.offPeakDays,
  );

  /// Off-peak changes all go to the engine together.
  void _setOffPeak(AppSettings next) {
    _pushOffPeak(next);
    _set(next);
  }

  void _set(AppSettings next) {
    state = next;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 400), () => SettingsService.save(state));
  }

  void setMaxConnections(int n) {
    rust.setMaxConnections(engine: _engine, n: n);
    _set(state.copyWith(maxConnections: n));
  }

  void setMaxSimultaneous(int n) {
    rust.setMaxSimultaneous(engine: _engine, n: n);
    _set(state.copyWith(maxSimultaneous: n));
  }

  void setDownloadLimitMbps(int mbps) {
    rust.setSpeedLimitBps(engine: _engine, bps: BigInt.from(mbps * _bytesPerMb));
    _set(state.copyWith(downloadLimitMbps: mbps));
  }

  void setCategorize(bool on) {
    rust.setCategorize(engine: _engine, on_: on);
    _set(state.copyWith(categorize: on));
  }

  void setNameConflict(NameConflict rule) {
    rust.setNameConflict(engine: _engine, rule: rule);
    _set(state.copyWith(nameConflict: rule));
  }

  /// Empty [path] goes back to the platform default. Only new downloads move.
  void setDownloadDir(String path) =>
      _set(state.copyWith(downloadDir: path, downloadTree: '', downloadLabel: ''));

  /// A folder picked with Android's folder picker; null goes back to the default.
  void setDownloadFolder(PickedFolder? folder) => _set(
    state.copyWith(
      downloadDir: folder?.path ?? '',
      downloadTree: folder?.tree ?? '',
      downloadLabel: folder?.label ?? '',
    ),
  );

  void setHiddenFolder(bool on) => _set(state.copyWith(hiddenFolder: on));

  void setWifiOnly(bool on) => _set(state.copyWith(wifiOnly: on));

  void setClipboardMonitor(bool on) => _set(state.copyWith(clipboardMonitor: on));

  void setQuickAddKey(bool on) => _set(state.copyWith(quickAddKey: on));

  void setNotifyWhenDone(bool on) => _set(state.copyWith(notifyWhenDone: on));

  void setUploadCap(bool on) => _set(state.copyWith(uploadCap: on));

  void setUploadLimitMbps(int mbps) => _set(state.copyWith(uploadLimitMbps: mbps));

  void setOffPeakFullSpeed(bool on) => _setOffPeak(state.copyWith(offPeakFullSpeed: on));

  void setOffPeakWindow(int startMin, int endMin) =>
      _setOffPeak(state.copyWith(offPeakStartMin: startMin, offPeakEndMin: endMin));

  void setOffPeakDays(int days) => _setOffPeak(state.copyWith(offPeakDays: days));

  void setThemeMode(ThemeMode mode) => _set(state.copyWith(themeMode: mode));

  void setPureBlack(bool on) => _set(state.copyWith(pureBlack: on));

  void setAccent(String id) => _set(state.copyWith(accent: id));

  void setActiveSort(ActiveSort order) => _set(state.copyWith(activeSort: order));

  void setDoneSort(DoneSort order) => _set(state.copyWith(doneSort: order));

  void setAutoUpdate(bool on) => _set(state.copyWith(autoUpdate: on));
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);
