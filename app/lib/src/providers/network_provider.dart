import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'settings_provider.dart';

/// The phone's connection: whether it is online, and whether it is metered
/// (mobile data, or Wi-Fi marked as metered).
typedef NetworkState = ({bool online, bool metered});

/// Android's connection, as `NetworkWatch.kt` reports it; desktop always
/// reads online and unmetered.
class NetworkNotifier extends Notifier<NetworkState> {
  static const _channel = MethodChannel('shinsoku/network');

  @override
  NetworkState build() {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'changed') state = _read(call.arguments);
      });
      ref.onDispose(() => _channel.setMethodCallHandler(null));
      Future.microtask(() async {
        try {
          state = _read(await _channel.invokeMethod<Object?>('state'));
        } on PlatformException {
          /* keep the guess */
        } on MissingPluginException {
          /* keep the guess */
        }
      });
    }
    return (online: true, metered: false);
  }

  static NetworkState _read(Object? args) {
    final m = (args as Map?) ?? const {};
    return (online: m['online'] == true, metered: m['metered'] == true);
  }
}

final networkProvider = NotifierProvider<NetworkNotifier, NetworkState>(NetworkNotifier.new);

/// Downloads wait: Settings say Wi-Fi only and the phone is on mobile data.
final networkHoldProvider = Provider<bool>(
  (ref) =>
      ref.watch(settingsProvider.select((s) => s.wifiOnly)) &&
      ref.watch(networkProvider.select((n) => n.metered)),
);
