import 'dart:io';

import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// Gives the screenshot harness folders of its own. It is the same program as
/// the installed app to the system, so without this whatever a mock leaves real
/// reads and writes the user's own settings, pairing and downloaded updates.
void useScratchStorage() => PathProviderPlatform.instance = _ScratchPaths();

class _ScratchPaths extends PathProviderPlatform {
  Future<String> _folder(String name) async {
    final d = Directory('${Directory.systemTemp.path}/shinsoku-screenshots/$name');
    return (await d.create(recursive: true)).path;
  }

  @override
  Future<String?> getApplicationSupportPath() => _folder('support');
  @override
  Future<String?> getApplicationDocumentsPath() => _folder('documents');
  @override
  Future<String?> getApplicationCachePath() => _folder('cache');
  @override
  Future<String?> getTemporaryPath() => _folder('temp');
  @override
  Future<String?> getDownloadsPath() => _folder('downloads');
}
