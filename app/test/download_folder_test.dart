import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/providers/downloads_provider.dart';
import 'package:shinsoku/src/providers/settings_provider.dart';
import 'package:shinsoku/src/rust/engine/download.dart' show NameConflict;
import 'package:shinsoku/src/services/settings_service.dart';

/// Settings held in memory: no engine to push to, no file to write.
class _Settings extends SettingsNotifier {
  _Settings(this._initial);
  final AppSettings _initial;

  @override
  AppSettings build() => _initial;

  void use(String dir) => state = state.copyWith(downloadDir: dir);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('shinsoku_folder_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ProviderContainer container(String picked) {
    final c = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith(() => _Settings(AppSettings(downloadDir: picked))),
        defaultDownloadDirProvider.overrideWith((ref) async => 'default'),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('the folder is saved with the settings, and empty by default', () {
    const s = AppSettings(downloadDir: '/data/downloads');
    expect(AppSettings.fromJson(s.toJson()).downloadDir, '/data/downloads');
    expect(AppSettings.fromJson(const {}).downloadDir, isEmpty);
  });

  test('the rule for a taken name is saved, and keeps both by default', () {
    const s = AppSettings(nameConflict: NameConflict.skip);
    expect(AppSettings.fromJson(s.toJson()).nameConflict, NameConflict.skip);
    expect(AppSettings.fromJson(const {}).nameConflict, NameConflict.rename);
    expect(AppSettings.fromJson(const {'nameConflict': 'bogus'}).nameConflict, NameConflict.rename);
  });

  test('no folder picked: downloads go to the default', () async {
    expect(await container('').read(downloadDirProvider.future), 'default');
  });

  test('a picked folder is used, and made if it is missing', () async {
    final picked = '${tmp.path}${Platform.pathSeparator}new';
    expect(await container(picked).read(downloadDirProvider.future), picked);
    expect(Directory(picked).existsSync(), isTrue);
  });

  test('a folder that cannot be made falls back to the default', () async {
    final file = File('${tmp.path}${Platform.pathSeparator}file')..writeAsStringSync('');
    final picked = '${file.path}${Platform.pathSeparator}sub';
    expect(await container(picked).read(downloadDirProvider.future), 'default');
  });

  test('changing the folder moves the next download', () async {
    final picked = tmp.path;
    final c = container('');
    final sub = c.listen(downloadDirProvider, (_, _) {});
    addTearDown(sub.close);
    expect(await c.read(downloadDirProvider.future), 'default');
    (c.read(settingsProvider.notifier) as _Settings).use(picked);
    expect(await c.read(downloadDirProvider.future), picked);
    (c.read(settingsProvider.notifier) as _Settings).use('');
    expect(await c.read(downloadDirProvider.future), 'default');
  });
}
