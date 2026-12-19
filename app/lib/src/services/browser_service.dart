import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/browser.dart';

/// The Android side of the built-in browser (`browser/Browser.kt`).
abstract final class BrowserChannel {
  static const _channel = MethodChannel('shinsoku/browser');
  static final _events = StreamController<Map<String, Object?>>.broadcast();
  static bool _listening = false;

  /// What the browser reports: a tab's state, a download, a page's media…
  static Stream<Map<String, Object?>> get events {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'event') {
          _events.add(Map<String, Object?>.from(call.arguments as Map));
        }
      });
    }
    return _events.stream;
  }

  static Future<T?> call<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

/// What the browser keeps between runs, as JSON in the app support folder:
/// settings, bookmarks, userscripts and the open tabs in `browser.json`, and
/// the history in `history.json`.
class BrowserStore {
  const BrowserStore();

  Future<File> _file(String name) async =>
      File('${(await getApplicationSupportDirectory()).path}/$name');

  Future<Map<String, dynamic>> load() => _read('browser.json');

  Future<List<Visit>> loadHistory() async {
    final m = await _read('history.json');
    return [
      for (final v in (m['visits'] as List? ?? const []))
        if (v is Map<String, dynamic>) Visit.fromJson(v),
    ];
  }

  Future<void> save(Map<String, dynamic> data) => _write('browser.json', data);

  Future<void> saveHistory(List<Visit> visits) =>
      _write('history.json', {'visits': visits.map((v) => v.toJson()).toList()});

  Future<Map<String, dynamic>> _read(String name) async {
    try {
      final f = await _file(name);
      if (await f.exists()) return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      /* unreadable: start afresh */
    }
    return {};
  }

  Future<void> _write(String name, Map<String, dynamic> data) async {
    try {
      final f = await _file(name);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(data));
      await tmp.rename(f.path);
    } catch (_) {
      /* best effort; what's in memory still drives this run */
    }
  }
}
