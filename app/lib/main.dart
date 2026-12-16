import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show AnyhowException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'src/platform.dart';
import 'src/providers/capture_provider.dart';
import 'src/providers/downloads_provider.dart';
import 'src/providers/finish_provider.dart';
import 'src/providers/progress_provider.dart';
import 'src/providers/settings_provider.dart';
import 'src/rust/api.dart' as rust;
import 'src/rust/frb_generated.dart';
import 'src/services/autostart_service.dart';
import 'src/services/settings_service.dart';
import 'src/services/tray_service.dart';
import 'src/services/version_service.dart';
import 'src/theme/app_theme.dart';
import 'src/theme/colors.dart';
import 'src/ui/desktop/desktop_shell.dart';
import 'src/ui/mobile/mobile_shell.dart';

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  // a new build starting itself in place of the installed one: no window
  if (args.contains(VersionService.applyFlag)) return _applyUpdate(args);

  // Persist the download list/history beside the app's other support files so
  // the queue and completed history survive restarts.
  final supportDir = await getApplicationSupportDirectory();
  final engine = rust.createEngine(dbPath: '${supportDir.path}/downloads.json');
  // Read before the first frame, so it's drawn in the chosen theme.
  final settings = await SettingsService.load();

  if (isDesktop) await _initWindow(args, settings);
  runApp(
    ProviderScope(
      overrides: [
        engineProvider.overrideWithValue(engine),
        settingsProvider.overrideWith(() => SettingsNotifier(settings)),
      ],
      child: const ShinsokuApp(),
    ),
  );
}

/// Run by the new build, from where it was unpacked, once the old copy has
/// been asked to quit: its files go in place of the installed ones (waiting
/// for the old copy to let go of them), then the installed app starts again,
/// updated, or as it was with why it couldn't be.
Future<void> _applyUpdate(List<String> args) async {
  final at = args.indexOf(VersionService.applyFlag);
  final to = at + 1 < args.length ? args[at + 1] : '';
  final from = File(Platform.resolvedExecutable).parent.path;
  var flag = VersionService.updatedFlag;
  try {
    if (to.isEmpty) throw StateError('No folder to update');
    await rust.applyUpdate(from: from, to: to);
  } catch (e) {
    flag = VersionService.failedFlag;
    await VersionService.saveFailure(e is AnyhowException ? e.message : '$e');
  }
  if (to.isNotEmpty) {
    await Process.start(
      '$to${Platform.pathSeparator}${VersionService.exeName}',
      [flag],
      mode: ProcessStartMode.detached,
      workingDirectory: to,
    );
  }
  exit(0);
}

Future<void> _initWindow(List<String> args, AppSettings settings) async {
  await windowManager.ensureInitialized();
  await TrayService.instance.init();
  final dark = switch (settings.themeMode) {
    ThemeMode.dark => true,
    ThemeMode.light => false,
    ThemeMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
  };
  final accent = SAccent.byId(settings.accent);
  windowManager.waitUntilReadyToShow(
    WindowOptions(
      size: const Size(1240, 800),
      minimumSize: const Size(900, 600),
      center: true,
      title: 'Shinsoku',
      // what shows before Flutter's first frame
      backgroundColor:
          (dark ? SColors.dark(accent, pureBlack: settings.pureBlack) : SColors.light(accent)).bg0,
      titleBarStyle: TitleBarStyle.hidden,
    ),
    () async {
      // started at sign-in: stay in the tray until the user opens the window
      if (args.contains(AutostartService.flag)) {
        await TrayService.instance.hideToTray();
      } else {
        await windowManager.show();
        await windowManager.focus();
      }
    },
  );
}

class ShinsokuApp extends ConsumerStatefulWidget {
  const ShinsokuApp({super.key});

  @override
  ConsumerState<ShinsokuApp> createState() => _ShinsokuAppState();
}

class _ShinsokuAppState extends ConsumerState<ShinsokuApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Instantiate the capture provider so the loopback server starts on launch
    // if browser integration was left enabled. The extension is desktop only.
    if (isDesktop) ref.read(captureProvider);
    // Load persisted settings and push them into the engine on launch.
    ref.read(settingsProvider);
    // Progress in the tray, or in the Android notification.
    ref.read(progressReporterProvider);
    // A notification as each download finishes.
    ref.read(finishReporterProvider);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Pause the live simulation timers while the window is hidden/minimized;
    // keep them running while focused or merely inactive (still visible).
    final running = state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    ref.read(downloadsProvider.notifier).setRunning(running);
    ref.read(globalSpeedHistoryProvider.notifier).setRunning(running);
  }

  @override
  Widget build(BuildContext context) {
    final (mode, pureBlack, accentId) = ref.watch(
      settingsProvider.select((s) => (s.themeMode, s.pureBlack, s.accent)),
    );
    final accent = SAccent.byId(accentId);
    return MaterialApp(
      title: 'Shinsoku',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(accent),
      darkTheme: AppTheme.dark(accent, pureBlack: pureBlack),
      themeMode: mode,
      home: isDesktop ? const DesktopShell() : const MobileShell(),
    );
  }
}
