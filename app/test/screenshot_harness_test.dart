import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shinsoku/src/providers/quick_add_provider.dart';
import 'package:shinsoku/src/providers/settings_provider.dart';
import 'package:shinsoku/src/providers/version_provider.dart';
import 'package:shinsoku/src/screenshots/mock_providers.dart';
import 'package:shinsoku/src/screenshots/scratch_storage.dart';

/// The harness runs beside the installed app: nothing it does may reach that
/// app's files.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('it keeps its files in folders of its own', () async {
    final before = PathProviderPlatform.instance;
    addTearDown(() => PathProviderPlatform.instance = before);
    useScratchStorage();
    final scratch = '${Directory.systemTemp.path}/shinsoku-screenshots/';
    for (final d in [
      await getApplicationSupportDirectory(),
      await getApplicationDocumentsDirectory(),
      await getApplicationCacheDirectory(),
      await getTemporaryDirectory(),
      (await getDownloadsDirectory())!,
    ]) {
      expect(d.path, startsWith(scratch));
    }
  });

  test('its updater and shortcut never ask for a folder or a key', () async {
    final before = PathProviderPlatform.instance;
    addTearDown(() => PathProviderPlatform.instance = before);
    final paths = _Watched();
    PathProviderPlatform.instance = paths;
    final box = ProviderContainer(overrides: screenshotOverrides);
    addTearDown(box.dispose);

    expect(box.read(updateProvider).stage, UpdateStage.upToDate);
    final update = box.read(updateProvider.notifier);
    await update.check();
    await update.download();
    await update.restartToUpdate();
    await Future<void>.delayed(Duration.zero);
    expect(box.read(updateProvider).stage, UpdateStage.upToDate);
    expect(box.read(updateProvider).justUpdated, isFalse);

    // the real one would answer null here and ask Windows for the key
    expect(box.read(settingsProvider).quickAddKey, isTrue);
    expect(box.read(quickAddKeyProvider), isTrue);
    expect(paths.asked, isEmpty);
  });

  test('a setting changed in it is saved to its own folder', () async {
    final before = PathProviderPlatform.instance;
    addTearDown(() => PathProviderPlatform.instance = before);
    final real = await Directory.systemTemp.createTemp('shinsoku-test-');
    addTearDown(() => real.delete(recursive: true));
    PathProviderPlatform.instance = _Watched(real.path);
    useScratchStorage();
    final saved = File('${(await getApplicationSupportDirectory()).path}/settings.json');
    if (saved.existsSync()) saved.deleteSync();
    final box = ProviderContainer(overrides: screenshotOverrides);
    addTearDown(box.dispose);
    box.read(settingsProvider.notifier).setThemeMode(ThemeMode.light);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(real.listSync(), isEmpty);
    expect(saved.existsSync(), isTrue);
  });
}

/// The installed app's folders, noting who asks.
class _Watched extends PathProviderPlatform {
  _Watched([this.path = 'unused']);
  final String path;
  final asked = <String>[];

  @override
  Future<String?> getApplicationSupportPath() async {
    asked.add('support');
    return path;
  }
}
