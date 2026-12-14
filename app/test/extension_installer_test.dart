import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/services/extension_installer.dart';

void main() {
  group('exeOf', () {
    test('takes a quoted path with arguments', () {
      expect(
        ExtensionInstaller.exeOf(r'"C:\Program Files\Zen Browser\zen.exe" -osint -url "%1"'),
        r'C:\Program Files\Zen Browser\zen.exe',
      );
    });

    test('takes an unquoted path up to the first space', () {
      expect(
        ExtensionInstaller.exeOf(r'C:\Apps\chrome.exe --single-argument %1'),
        r'C:\Apps\chrome.exe',
      );
      expect(ExtensionInstaller.exeOf('/usr/bin/firefox'), '/usr/bin/firefox');
    });

    test('gives nothing for an empty or broken command', () {
      expect(ExtensionInstaller.exeOf(null), isNull);
      expect(ExtensionInstaller.exeOf('"'), isNull);
    });
  });

  group('fromExe', () {
    test('knows Chromium browsers and the scheme of their pages', () {
      final edge = ExtensionInstaller.fromExe(
        r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
      )!;
      expect((edge.name, edge.engine, edge.scheme), ('Edge', BrowserEngine.chromium, 'edge'));
      final chrome = ExtensionInstaller.fromExe('/usr/bin/google-chrome-stable')!;
      expect((chrome.name, chrome.scheme), ('Chrome', 'chrome'));
    });

    test('knows Firefox and its forks', () {
      for (final (exe, name) in [
        (r'C:\Program Files\Mozilla Firefox\firefox.exe', 'Firefox'),
        (r'C:\Program Files\Zen Browser\ZEN.EXE', 'Zen'),
        ('/usr/bin/librewolf', 'LibreWolf'),
      ]) {
        final b = ExtensionInstaller.fromExe(exe)!;
        expect((b.name, b.engine), (name, BrowserEngine.gecko));
      }
    });

    test('skips browsers it cannot add the extension to', () {
      expect(
        ExtensionInstaller.fromExe(r'C:\Program Files\Internet Explorer\iexplore.exe'),
        isNull,
      );
    });
  });
}
