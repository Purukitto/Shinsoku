import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:win32_registry/win32_registry.dart';

import 'file_actions.dart';

enum BrowserEngine { chromium, gecko }

/// A browser the extension can go into.
class Browser {
  const Browser({
    required this.name,
    required this.exe,
    required this.engine,
    required this.scheme,
    this.isDefault = false,
  });

  final String name;
  final String exe;
  final BrowserEngine engine;

  /// Scheme of its internal pages: chrome, edge, brave, vivaldi or about.
  final String scheme;
  final bool isDefault;

  Browser asDefault() =>
      Browser(name: name, exe: exe, engine: engine, scheme: scheme, isDefault: true);
}

/// What is left for the user to do in the browser.
enum InstallStep {
  /// The browser asks to add the signed package; one click.
  confirm,

  /// Developer mode, then load the unpacked folder: Chromium has no other way
  /// for an extension that isn't in its store.
  loadUnpacked,

  /// No signed package in this build, so Firefox can only load it until it
  /// restarts.
  loadTemporary,
}

class InstallResult {
  const InstallResult(this.browser, this.step, this.path);

  final Browser browser;
  final InstallStep step;

  /// The folder or manifest to load, also put on the clipboard; empty for
  /// [InstallStep.confirm].
  final String path;
}

/// Hands the extension that ships beside the app to a browser on this machine.
abstract final class ExtensionInstaller {
  /// exe name (lowercase, no extension) -> (name, engine, scheme).
  static const _known = <String, (String, BrowserEngine, String)>{
    'chrome': ('Chrome', BrowserEngine.chromium, 'chrome'),
    'google-chrome': ('Chrome', BrowserEngine.chromium, 'chrome'),
    'google-chrome-stable': ('Chrome', BrowserEngine.chromium, 'chrome'),
    'chromium': ('Chromium', BrowserEngine.chromium, 'chrome'),
    'chromium-browser': ('Chromium', BrowserEngine.chromium, 'chrome'),
    'msedge': ('Edge', BrowserEngine.chromium, 'edge'),
    'microsoft-edge': ('Edge', BrowserEngine.chromium, 'edge'),
    'microsoft-edge-stable': ('Edge', BrowserEngine.chromium, 'edge'),
    'brave': ('Brave', BrowserEngine.chromium, 'brave'),
    'brave-browser': ('Brave', BrowserEngine.chromium, 'brave'),
    'vivaldi': ('Vivaldi', BrowserEngine.chromium, 'vivaldi'),
    'vivaldi-stable': ('Vivaldi', BrowserEngine.chromium, 'vivaldi'),
    'firefox': ('Firefox', BrowserEngine.gecko, 'about'),
    'zen': ('Zen', BrowserEngine.gecko, 'about'),
    'zen-browser': ('Zen', BrowserEngine.gecko, 'about'),
    'librewolf': ('LibreWolf', BrowserEngine.gecko, 'about'),
    'floorp': ('Floorp', BrowserEngine.gecko, 'about'),
    'waterfox': ('Waterfox', BrowserEngine.gecko, 'about'),
  };

  /// The copy built into the app, beside the executable.
  static Directory get _bundled =>
      Directory('${File(Platform.resolvedExecutable).parent.path}/extension');

  static File get _signedXpi => File('${_bundled.path}/shinsoku-capture.xpi');

  static bool get available => Directory('${_bundled.path}/chromium').existsSync();

  /// Installed browsers we know how to add the extension to, the default first.
  static List<Browser> findBrowsers() {
    try {
      final found = Platform.isWindows ? _windowsBrowsers() : _linuxBrowsers();
      found.sort((a, b) => (b.isDefault ? 1 : 0) - (a.isDefault ? 1 : 0));
      return found;
    } on Exception {
      return const [];
    }
  }

  /// Opens the browser where the extension goes in, and does as much of it as
  /// the browser allows. The caller opens the app's pairing window first.
  static Future<InstallResult> install(Browser b) async {
    if (b.engine == BrowserEngine.gecko && _signedXpi.existsSync()) {
      // a local .xpi opened in Firefox brings up its install prompt; as a file://
      // link, since Zen sends a bare path to the search engine
      final xpi = Uri.file(_signedXpi.absolute.path, windows: Platform.isWindows).toString();
      await Process.start(b.exe, [xpi], mode: ProcessStartMode.detached);
      return InstallResult(b, InstallStep.confirm, '');
    }
    final dir = await _stage(b.engine == BrowserEngine.chromium ? 'chromium' : 'firefox');
    if (b.engine == BrowserEngine.chromium) {
      await Process.start(b.exe, ['${b.scheme}://extensions'], mode: ProcessStartMode.detached);
      await Clipboard.setData(ClipboardData(text: dir.path));
      await FileActions.showInFolder(dir.path);
      return InstallResult(b, InstallStep.loadUnpacked, dir.path);
    }
    final manifest = '${dir.path}${Platform.pathSeparator}manifest.json';
    await Process.start(b.exe, [
      'about:debugging#/runtime/this-firefox',
    ], mode: ProcessStartMode.detached);
    await Clipboard.setData(ClipboardData(text: manifest));
    return InstallResult(b, InstallStep.loadTemporary, manifest);
  }

  /// Keeps a copy a browser already loads in step with this version of the
  /// app: an unpacked extension is read from disk each time the browser starts.
  static Future<void> refreshStaged() async {
    if (!available) return;
    for (final browser in const ['chromium', 'firefox']) {
      try {
        final staged = await _stageDir(browser);
        if (!File('${staged.path}/manifest.json').existsSync()) continue;
        if (!await _sameFiles(Directory('${_bundled.path}/$browser'), staged)) {
          await _stage(browser);
        }
      } on Exception {
        // the next Add to browser copies it again
      }
    }
  }

  /// The app's folder can be replaced on update, so browsers load a copy kept
  /// in app data.
  static Future<Directory> _stageDir(String browser) async {
    final support = await getApplicationSupportDirectory();
    return Directory(
      '${support.path}${Platform.pathSeparator}extension${Platform.pathSeparator}$browser',
    );
  }

  static Future<Directory> _stage(String browser) async {
    final from = Directory('${_bundled.path}/$browser');
    final to = await _stageDir(browser);
    try {
      if (to.existsSync()) await to.delete(recursive: true);
    } on FileSystemException {
      // a file held open; overwriting below still updates the rest
    }
    await to.create(recursive: true);
    await for (final e in from.list(recursive: true)) {
      final rel = e.path.substring(from.path.length + 1);
      final target = '${to.path}${Platform.pathSeparator}$rel';
      if (e is Directory) {
        await Directory(target).create(recursive: true);
      } else if (e is File) {
        await File(target).parent.create(recursive: true);
        await e.copy(target);
      }
    }
    return to;
  }

  /// Whether every file in [from] is in [to] with the same bytes. The whole
  /// extension is a few dozen kilobytes.
  static Future<bool> _sameFiles(Directory from, Directory to) async {
    await for (final e in from.list(recursive: true)) {
      if (e is! File) continue;
      final other = File('${to.path}${e.path.substring(from.path.length)}');
      if (!other.existsSync()) return false;
      final (a, b) = (await e.readAsBytes(), await other.readAsBytes());
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
    }
    return true;
  }

  @visibleForTesting
  static Browser? fromExe(String exe, {bool isDefault = false}) {
    final base = exe.split(RegExp(r'[\\/]')).last.toLowerCase().replaceAll('.exe', '');
    final known = _known[base];
    if (known == null) return null;
    final (name, engine, scheme) = known;
    return Browser(name: name, exe: exe, engine: engine, scheme: scheme, isDefault: isDefault);
  }

  /// Registered browsers, from the keys Windows' Default apps lists.
  static List<Browser> _windowsBrowsers() {
    final byExe = <String, Browser>{};
    for (final hive in [CURRENT_USER, LOCAL_MACHINE]) {
      final RegistryKey clients;
      try {
        clients = hive.open(r'SOFTWARE\Clients\StartMenuInternet');
      } on Exception {
        continue;
      }
      try {
        for (final name in clients.keys) {
          try {
            final exe = exeOf(clients.getString('', path: '$name\\shell\\open\\command'));
            final b = exe == null ? null : fromExe(exe);
            if (b != null) byExe.putIfAbsent(b.exe.toLowerCase(), () => b);
          } on Exception {
            // a half-uninstalled browser
          }
        }
      } finally {
        clients.close();
      }
    }
    final def = _windowsDefaultExe()?.toLowerCase();
    if (def != null && byExe[def] != null) byExe[def] = byExe[def]!.asDefault();
    return byExe.values.toList();
  }

  static String? _windowsDefaultExe() {
    try {
      final progId = CURRENT_USER.open(
        r'Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice',
      );
      final String? id;
      try {
        id = progId.getString('ProgId');
      } finally {
        progId.close();
      }
      if (id == null) return null;
      final classes = CLASSES_ROOT.open('$id\\shell\\open\\command');
      try {
        return exeOf(classes.getString(''));
      } finally {
        classes.close();
      }
    } on Exception {
      return null;
    }
  }

  /// The executable from a shell command line: quoted, or up to the first space.
  @visibleForTesting
  static String? exeOf(String? command) {
    if (command == null) return null;
    final c = command.trim();
    if (c.startsWith('"')) {
      final end = c.indexOf('"', 1);
      return end > 1 ? c.substring(1, end) : null;
    }
    final space = c.indexOf(' ');
    return space < 0 ? c : c.substring(0, space);
  }

  /// Known browser commands on PATH.
  static List<Browser> _linuxBrowsers() {
    final dirs = (Platform.environment['PATH'] ?? '').split(':').where((d) => d.isNotEmpty);
    final byName = <String, Browser>{};
    for (final cmd in _known.keys) {
      for (final d in dirs) {
        final f = File('$d/$cmd');
        if (!f.existsSync()) continue;
        final b = fromExe(f.path);
        if (b != null) byName.putIfAbsent(b.name, () => b);
        break;
      }
    }
    final def = _linuxDefault();
    return [
      for (final b in byName.values)
        if (def != null && def.toLowerCase().contains(b.name.toLowerCase())) b.asDefault() else b,
    ];
  }

  /// The default browser's desktop file name, such as firefox.desktop.
  static String? _linuxDefault() {
    try {
      final r = Process.runSync('xdg-settings', ['get', 'default-web-browser']);
      return r.exitCode == 0 ? (r.stdout as String).trim() : null;
    } on Exception {
      return null;
    }
  }
}
