import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:path_provider/path_provider.dart';

import '../models/list_query.dart';
import '../models/off_peak.dart';
import '../rust/engine/download.dart' show NameConflict;

/// User-tunable engine + app settings. Engine-applied values (connections,
/// simultaneous, download limit, categorize, name rule, off-peak hours) are pushed into the Rust
/// core on load and on change; the rest gate app-side behaviour (download folder,
/// Wi-Fi only, clipboard monitor, notifications, appearance, list order) or are stored for a
/// feature not yet active (upload cap — there is no seeding/upload path in the engine
/// yet).
class AppSettings {
  const AppSettings({
    this.maxConnections = 8,
    this.maxSimultaneous = 3,
    this.downloadLimitMbps = 0,
    this.categorize = true,
    this.nameConflict = NameConflict.rename,
    this.downloadDir = '',
    this.downloadTree = '',
    this.downloadLabel = '',
    this.hiddenFolder = false,
    this.wifiOnly = false,
    this.clipboardMonitor = true,
    this.quickAddKey = true,
    this.notifyWhenDone = true,
    this.uploadCap = true,
    this.uploadLimitMbps = 20,
    this.offPeakFullSpeed = true,
    this.offPeakStartMin = 23 * 60,
    this.offPeakEndMin = 7 * 60,
    this.offPeakDays = OffPeakHours.everyDay,
    this.themeMode = ThemeMode.system,
    this.pureBlack = false,
    this.accent = 'volt',
    this.activeSort = ActiveSort.status,
    this.doneSort = DoneSort.newest,
    this.autoUpdate = true,
  });

  final int maxConnections; // segments per download
  final int maxSimultaneous;
  final int downloadLimitMbps; // 0 = unlimited
  final bool categorize;

  /// What a new download does when a file with its name is already there.
  final NameConflict nameConflict;

  /// Where new downloads go; empty means the platform default (see
  /// `downloadDirProvider`).
  final String downloadDir;

  /// Android: the folder picker's link to the download folder, when Android
  /// lets the engine write there only through it; finished files are then
  /// moved in from [downloadDir], a staging folder. Empty otherwise.
  final String downloadTree;

  /// Android: what to show for the picked download folder.
  final String downloadLabel;

  /// Android: new downloads go to Shinsoku's own folder, which the gallery
  /// and other apps don't see.
  final bool hiddenFolder;

  /// Android: downloads run only on Wi-Fi, and wait on mobile data.
  final bool wifiOnly;
  final bool clipboardMonitor;

  /// Alt+Shift+D in any app brings up the Add dialog (Windows).
  final bool quickAddKey;

  /// A notification when a download finishes or fails.
  final bool notifyWhenDone;
  final bool uploadCap;
  final int uploadLimitMbps;

  /// Lift the download limit during off-peak hours.
  final bool offPeakFullSpeed;
  final int offPeakStartMin; // minutes since midnight
  final int offPeakEndMin;

  /// Days off-peak hours begin on: bit 0 = Monday … bit 6 = Sunday.
  final int offPeakDays;

  final ThemeMode themeMode;

  /// True black instead of near-black in dark mode, for OLED screens.
  final bool pureBlack;

  final String accent; // an SAccent id

  /// Order of the Downloading list.
  final ActiveSort activeSort;

  /// Order of the Completed list.
  final DoneSort doneSort;

  /// Fetch a newer version in the background, ready for the next restart.
  final bool autoUpdate;

  OffPeakHours get offPeakHours =>
      OffPeakHours(startMin: offPeakStartMin, endMin: offPeakEndMin, days: offPeakDays);

  AppSettings copyWith({
    int? maxConnections,
    int? maxSimultaneous,
    int? downloadLimitMbps,
    bool? categorize,
    NameConflict? nameConflict,
    String? downloadDir,
    String? downloadTree,
    String? downloadLabel,
    bool? hiddenFolder,
    bool? wifiOnly,
    bool? clipboardMonitor,
    bool? quickAddKey,
    bool? notifyWhenDone,
    bool? uploadCap,
    int? uploadLimitMbps,
    bool? offPeakFullSpeed,
    int? offPeakStartMin,
    int? offPeakEndMin,
    int? offPeakDays,
    ThemeMode? themeMode,
    bool? pureBlack,
    String? accent,
    ActiveSort? activeSort,
    DoneSort? doneSort,
    bool? autoUpdate,
  }) => AppSettings(
    maxConnections: maxConnections ?? this.maxConnections,
    maxSimultaneous: maxSimultaneous ?? this.maxSimultaneous,
    downloadLimitMbps: downloadLimitMbps ?? this.downloadLimitMbps,
    categorize: categorize ?? this.categorize,
    nameConflict: nameConflict ?? this.nameConflict,
    downloadDir: downloadDir ?? this.downloadDir,
    downloadTree: downloadTree ?? this.downloadTree,
    downloadLabel: downloadLabel ?? this.downloadLabel,
    hiddenFolder: hiddenFolder ?? this.hiddenFolder,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    clipboardMonitor: clipboardMonitor ?? this.clipboardMonitor,
    quickAddKey: quickAddKey ?? this.quickAddKey,
    notifyWhenDone: notifyWhenDone ?? this.notifyWhenDone,
    uploadCap: uploadCap ?? this.uploadCap,
    uploadLimitMbps: uploadLimitMbps ?? this.uploadLimitMbps,
    offPeakFullSpeed: offPeakFullSpeed ?? this.offPeakFullSpeed,
    offPeakStartMin: offPeakStartMin ?? this.offPeakStartMin,
    offPeakEndMin: offPeakEndMin ?? this.offPeakEndMin,
    offPeakDays: offPeakDays ?? this.offPeakDays,
    themeMode: themeMode ?? this.themeMode,
    pureBlack: pureBlack ?? this.pureBlack,
    accent: accent ?? this.accent,
    activeSort: activeSort ?? this.activeSort,
    doneSort: doneSort ?? this.doneSort,
    autoUpdate: autoUpdate ?? this.autoUpdate,
  );

  Map<String, dynamic> toJson() => {
    'maxConnections': maxConnections,
    'maxSimultaneous': maxSimultaneous,
    'downloadLimitMbps': downloadLimitMbps,
    'categorize': categorize,
    'nameConflict': nameConflict.name,
    'downloadDir': downloadDir,
    'downloadTree': downloadTree,
    'downloadLabel': downloadLabel,
    'hiddenFolder': hiddenFolder,
    'wifiOnly': wifiOnly,
    'clipboardMonitor': clipboardMonitor,
    'quickAddKey': quickAddKey,
    'notifyWhenDone': notifyWhenDone,
    'uploadCap': uploadCap,
    'uploadLimitMbps': uploadLimitMbps,
    // named before the hours also scheduled downloads
    'offPeak': offPeakFullSpeed,
    'offPeakStartMin': offPeakStartMin,
    'offPeakEndMin': offPeakEndMin,
    'offPeakDays': offPeakDays,
    'themeMode': themeMode.name,
    'pureBlack': pureBlack,
    'accent': accent,
    'activeSort': activeSort.name,
    'doneSort': doneSort.name,
    'autoUpdate': autoUpdate,
  };

  factory AppSettings.fromJson(Map<String, dynamic> m) {
    const d = AppSettings();
    return AppSettings(
      maxConnections: m['maxConnections'] as int? ?? d.maxConnections,
      maxSimultaneous: m['maxSimultaneous'] as int? ?? d.maxSimultaneous,
      downloadLimitMbps: m['downloadLimitMbps'] as int? ?? d.downloadLimitMbps,
      categorize: m['categorize'] as bool? ?? d.categorize,
      nameConflict: NameConflict.values.asNameMap()[m['nameConflict']] ?? d.nameConflict,
      downloadDir: m['downloadDir'] as String? ?? d.downloadDir,
      downloadTree: m['downloadTree'] as String? ?? d.downloadTree,
      downloadLabel: m['downloadLabel'] as String? ?? d.downloadLabel,
      hiddenFolder: m['hiddenFolder'] as bool? ?? d.hiddenFolder,
      wifiOnly: m['wifiOnly'] as bool? ?? d.wifiOnly,
      clipboardMonitor: m['clipboardMonitor'] as bool? ?? d.clipboardMonitor,
      quickAddKey: m['quickAddKey'] as bool? ?? d.quickAddKey,
      notifyWhenDone: m['notifyWhenDone'] as bool? ?? d.notifyWhenDone,
      uploadCap: m['uploadCap'] as bool? ?? d.uploadCap,
      uploadLimitMbps: m['uploadLimitMbps'] as int? ?? d.uploadLimitMbps,
      offPeakFullSpeed: m['offPeak'] as bool? ?? d.offPeakFullSpeed,
      offPeakStartMin: m['offPeakStartMin'] as int? ?? d.offPeakStartMin,
      offPeakEndMin: m['offPeakEndMin'] as int? ?? d.offPeakEndMin,
      offPeakDays: m['offPeakDays'] as int? ?? d.offPeakDays,
      themeMode: ThemeMode.values.asNameMap()[m['themeMode']] ?? d.themeMode,
      pureBlack: m['pureBlack'] as bool? ?? d.pureBlack,
      accent: m['accent'] as String? ?? d.accent,
      activeSort: ActiveSort.values.asNameMap()[m['activeSort']] ?? d.activeSort,
      doneSort: DoneSort.values.asNameMap()[m['doneSort']] ?? d.doneSort,
      autoUpdate: m['autoUpdate'] as bool? ?? d.autoUpdate,
    );
  }
}

/// Loads/saves [AppSettings] as JSON in the app support dir (sibling to the
/// download store and capture config).
class SettingsService {
  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/settings.json');
  }

  static Future<AppSettings> load() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        return AppSettings.fromJson(m);
      }
    } catch (_) {
      /* fall through to defaults */
    }
    return const AppSettings();
  }

  static Future<void> save(AppSettings s) async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode(s.toJson()));
    } catch (_) {
      /* best-effort; in-memory state still drives the session */
    }
  }
}
