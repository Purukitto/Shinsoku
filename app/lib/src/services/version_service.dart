import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../rust/api.dart' as rust;
import '../store.dart';

/// The newest published GitHub release.
class Release {
  const Release({
    required this.version,
    required this.pageUrl,
    required this.notes,
    required this.assets,
  });

  /// Without the leading "v", e.g. "0.6.0".
  final String version;
  final String pageUrl;

  /// Its notes, in Markdown: the version's section of the changelog.
  final String notes;

  /// File name → download URL.
  final Map<String, String> assets;
}

/// The running version, the releases on GitHub, and the files an update leaves
/// in the app's data: the new build, its notes, and the downloads to resume.
abstract final class VersionService {
  static const _owner = 'purukitto';
  static const _repo = 'Shinsoku';

  /// The Android side (`MainActivity.kt`): the phone's ABI, and the installer.
  static const _update = MethodChannel('shinsoku/update');

  /// Started with this and the installed folder, a new copy puts itself in
  /// place of the installed one once that has quit, then starts it.
  static const applyFlag = '--apply-update';

  /// The updated app is started with this; with [failedFlag] when the new
  /// files couldn't go in, and the old version starts again.
  static const updatedFlag = '--updated';
  static const failedFlag = '--update-failed';

  static Future<String> current() async {
    final info = await PackageInfo.fromPlatform();
    return info.version;
  }

  /// The latest published release; null when GitHub can't be reached or has
  /// none.
  static Future<Release?> latest() async {
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await client.getUrl(
        Uri.https('api.github.com', '/repos/$_owner/$_repo/releases/latest'),
      );
      req.headers
        ..set(HttpHeaders.userAgentHeader, 'Shinsoku-UpdateCheck')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null; // no releases yet, rate-limited, etc.
      final body = await res.transform(utf8.decoder).join();
      return parseRelease(jsonDecode(body) as Map<String, dynamic>);
    } catch (_) {
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  /// A release from the GitHub API's JSON; null when it lacks a version or page.
  @visibleForTesting
  static Release? parseRelease(Map<String, dynamic> json) {
    final version = (json['tag_name'] as String? ?? '').trim().replaceFirst(RegExp(r'^v'), '');
    final url = (json['html_url'] as String? ?? '').trim();
    if (version.isEmpty || url.isEmpty) return null;
    return Release(
      version: version,
      pageUrl: url,
      notes: json['body'] as String? ?? '',
      assets: {
        for (final a in (json['assets'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>())
          if (a['name'] case final String name)
            if (a['browser_download_url'] case final String url) name: url,
      },
    );
  }

  static bool isNewer(String a, String b) {
    final pa = _parse(a), pb = _parse(b);
    for (var i = 0; i < 3; i++) {
      if (pa[i] != pb[i]) return pa[i] > pb[i];
    }
    return false;
  }

  // "X.Y.Z" → [X, Y, Z], dropping any pre-release/build suffix.
  static List<int> _parse(String v) {
    final core = v.split(RegExp(r'[-+]')).first.split('.');
    return List<int>.generate(3, (i) => i < core.length ? int.tryParse(core[i]) ?? 0 : 0);
  }

  /// The release file this copy updates from; null where it can't update
  /// itself.
  static Future<String?> assetFor(String version) async {
    if (Platform.isWindows) return 'Shinsoku-$version-windows-x64.zip';
    if (Platform.isLinux) return 'Shinsoku-$version-linux-x64.tar.gz';
    if (Platform.isAndroid) {
      final abi = await _update.invokeMethod<String>('abi');
      return abi == null ? null : 'Shinsoku-$version-android-$abi.apk';
    }
    return null;
  }

  /// Where the app is installed, on desktop.
  static String get installDir => File(Platform.resolvedExecutable).parent.path;

  static String get exeName => Platform.isWindows ? 'shinsoku.exe' : 'shinsoku';

  /// Whether this copy can update itself: a release build that knows the key
  /// releases are signed with, outside Google Play, and on desktop one that
  /// may write where it is installed. Otherwise an update links to its page.
  static bool get canInstall =>
      kReleaseMode &&
      store != Store.play &&
      rust.updateSigningKnown() &&
      (Platform.isAndroid ||
          ((Platform.isWindows || Platform.isLinux) && rust.installDirWritable(dir: installDir)));

  /// Updates and what they leave behind, beside the app's other data.
  static Future<Directory> dir() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/updates');

  /// The new copy in [staged] puts itself in place of this one once it quits.
  static Future<void> startApplying(String staged) => Process.start(
    '$staged${Platform.pathSeparator}$exeName',
    [applyFlag, installDir],
    mode: ProcessStartMode.detached,
    workingDirectory: staged,
  );

  /// Hands [apk] to Android's installer: 'started', or 'permission' when
  /// Shinsoku first has to be allowed to install apps (Android's settings
  /// page for that has been opened).
  static Future<String> install(String apk) async =>
      await _update.invokeMethod<String>('install', apk) ?? 'failed';

  /// Notes the downloads to carry on after the restart.
  static Future<void> saveResume(List<String> ids) async {
    final d = await dir();
    await d.create(recursive: true);
    await File(
      '${d.path}/resume.json',
    ).writeAsString(jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'ids': ids}));
  }

  /// The downloads to carry on, noted under half an hour ago; read once.
  static Future<List<String>> takeResume() async {
    try {
      final f = File('${(await dir()).path}/resume.json');
      if (!await f.exists()) return const [];
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      await f.delete();
      final at = DateTime.fromMillisecondsSinceEpoch(m['at'] as int);
      if (DateTime.now().difference(at) > const Duration(minutes: 30)) return const [];
      return (m['ids'] as List<dynamic>).cast<String>();
    } catch (_) {
      return const [];
    }
  }

  /// Keeps a downloaded version's notes, for its "What's new" once it runs.
  static Future<void> saveNotes(String version, String notes) async {
    final d = await dir();
    await d.create(recursive: true);
    await File(
      '${d.path}/notes.json',
    ).writeAsString(jsonEncode({'version': version, 'notes': notes}));
  }

  static Future<String?> notesFor(String version) async {
    try {
      final m =
          jsonDecode(await File('${(await dir()).path}/notes.json').readAsString())
              as Map<String, dynamic>;
      return m['version'] == version ? m['notes'] as String? : null;
    } catch (_) {
      return null;
    }
  }

  /// The version that ran last, swapped for [current].
  static Future<String?> swapLastRun(String current) async {
    try {
      final d = await dir();
      await d.create(recursive: true);
      final f = File('${d.path}/last_run.txt');
      final last = await f.exists() ? (await f.readAsString()).trim() : null;
      await f.writeAsString(current);
      return last;
    } catch (_) {
      return null;
    }
  }

  /// Why the last update couldn't go in, written by the copy that tried; read
  /// once.
  static Future<String?> takeFailure() async {
    try {
      final f = File('${(await dir()).path}/failed.txt');
      if (!await f.exists()) return null;
      final why = await f.readAsString();
      await f.delete();
      return why;
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveFailure(String why) async {
    final d = await dir();
    await d.create(recursive: true);
    await File('${d.path}/failed.txt').writeAsString(why);
  }

  /// Drops downloaded builds once they are no longer needed.
  static Future<void> clearBuilds() async {
    try {
      await for (final e in (await dir()).list()) {
        if (e is Directory) await e.delete(recursive: true);
      }
    } catch (_) {
      /* nothing there yet, or still in use: next time */
    }
  }
}

/// The bullets of release notes in Markdown, without their Markdown: what a
/// "What's new" shows. Continuation lines join their bullet.
List<String> noteBullets(String markdown) {
  final out = <String>[];
  for (final raw in markdown.split('\n')) {
    final line = raw.trimRight();
    if (line.startsWith('- ')) {
      out.add(line.substring(2).trim());
    } else if (out.isNotEmpty && line.startsWith('  ') && line.trim().isNotEmpty) {
      out[out.length - 1] = '${out.last} ${line.trim()}';
    }
  }
  return [for (final b in out) b.replaceAll('**', '').replaceAll('`', '')];
}
