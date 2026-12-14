import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

/// A browser the user let in: the key its extension made, what it calls itself,
/// and when (epoch ms).
class PairedBrowser {
  const PairedBrowser({required this.key, required this.name, required this.at});

  final String key;
  final String name;
  final int at;

  /// The code its extension showed when it asked ("A3F-91C").
  String get code {
    final k = key.length < 6 ? key.toUpperCase() : key.substring(0, 6).toUpperCase();
    return k.length < 6 ? k : '${k.substring(0, 3)}-${k.substring(3)}';
  }

  Map<String, dynamic> toJson() => {'key': key, 'name': name, 'at': at};

  static PairedBrowser? fromJson(Object? j) {
    if (j is! Map) return null;
    final key = j['key'];
    if (key is! String || key.isEmpty) return null;
    return PairedBrowser(
      key: key,
      name: j['name'] as String? ?? 'A browser',
      at: j['at'] as int? ?? 0,
    );
  }
}

/// Persisted browser-capture settings: whether the loopback server is on, the
/// port the extension posts to, the shared token guarding it, and the browsers
/// let in with keys of their own.
class CaptureConfig {
  const CaptureConfig({
    required this.enabled,
    required this.port,
    required this.token,
    this.paired = const [],
  });

  final bool enabled;
  final int port;
  final String token;
  final List<PairedBrowser> paired;

  CaptureConfig copyWith({bool? enabled, int? port, String? token, List<PairedBrowser>? paired}) =>
      CaptureConfig(
        enabled: enabled ?? this.enabled,
        port: port ?? this.port,
        token: token ?? this.token,
        paired: paired ?? this.paired,
      );
}

/// Loads/saves [CaptureConfig] as JSON in the app support dir. The token is
/// generated once on first run so the extension pairs against a stable secret.
class CaptureService {
  static const _defaultPort = 7878;

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/capture.json');
  }

  static Future<CaptureConfig> load() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final token = (m['token'] as String?)?.trim();
        if (token != null && token.isNotEmpty) {
          return CaptureConfig(
            enabled: m['enabled'] as bool? ?? false,
            port: m['port'] as int? ?? _defaultPort,
            token: token,
            paired: [for (final p in m['paired'] as List? ?? const []) ?PairedBrowser.fromJson(p)],
          );
        }
      }
    } catch (_) {
      /* fall through to fresh defaults */
    }
    final fresh = CaptureConfig(enabled: false, port: _defaultPort, token: _genToken());
    await save(fresh);
    return fresh;
  }

  static Future<void> save(CaptureConfig c) async {
    try {
      final f = await _file();
      await f.writeAsString(
        jsonEncode({
          'enabled': c.enabled,
          'port': c.port,
          'token': c.token,
          'paired': [for (final p in c.paired) p.toJson()],
        }),
      );
    } catch (_) {
      /* best-effort; in-memory state still drives the session */
    }
  }

  static String _genToken() {
    final r = Random.secure();
    return List<int>.generate(
      16,
      (_) => r.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
