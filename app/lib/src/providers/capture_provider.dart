import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api.dart' as rust;
import '../services/capture_service.dart';
import '../services/extension_installer.dart';
import 'downloads_provider.dart';

/// Live state of the browser-capture server. [port] is the actually-bound port
/// (the extension must use it); [running] is false if binding failed.
class CaptureState {
  const CaptureState({
    required this.enabled,
    required this.running,
    required this.port,
    required this.token,
    this.paired = const [],
  });

  final bool enabled;
  final bool running;
  final int port;
  final String token;

  /// Browsers let in, oldest first.
  final List<PairedBrowser> paired;

  CaptureState copyWith({
    bool? enabled,
    bool? running,
    int? port,
    String? token,
    List<PairedBrowser>? paired,
  }) => CaptureState(
    enabled: enabled ?? this.enabled,
    running: running ?? this.running,
    port: port ?? this.port,
    token: token ?? this.token,
    paired: paired ?? this.paired,
  );

  CaptureConfig get config =>
      CaptureConfig(enabled: enabled, port: port, token: token, paired: paired);

  static const empty = CaptureState(enabled: false, running: false, port: 0, token: '');

  /// Single copy-paste pairing code carrying host+port+token; the extension
  /// decodes it to fill all its fields at once. The server always binds
  /// loopback, so host is fixed.
  String get pairingCode {
    if (token.isEmpty || port == 0) return '';
    final payload = jsonEncode({'h': '127.0.0.1', 'p': port, 't': token});
    return 'shnsk_${base64.encode(utf8.encode(payload))}';
  }
}

class CaptureNotifier extends Notifier<CaptureState> {
  @override
  CaptureState build() {
    // A new download folder applies to the next capture, keeping the server's port.
    ref.listen(downloadDirProvider, (_, next) {
      if (next case AsyncData(:final value) when state.running) {
        rust.setCaptureDir(engine: ref.read(engineProvider), destDir: value);
      }
    });
    Future.microtask(_init);
    return CaptureState.empty;
  }

  Future<void> _init() async {
    final cfg = await CaptureService.load();
    state = CaptureState(
      enabled: cfg.enabled,
      running: false,
      port: cfg.port,
      token: cfg.token,
      paired: cfg.paired,
    );
    if (cfg.enabled) await _start();
    unawaited(ExtensionInstaller.refreshStaged());
  }

  /// Browsers kept at most; letting in another forgets the oldest.
  static const maxPaired = 8;

  /// Let in ([allow]) or turn away the browser asking. Returns the browser let in.
  Future<PairedBrowser?> answer({required bool allow}) async {
    final got = rust.answerCapturePair(engine: ref.read(engineProvider), allow: allow);
    if (got == null) return null;
    final browser = PairedBrowser(
      key: got.key,
      name: got.browser,
      at: DateTime.now().millisecondsSinceEpoch,
    );
    final kept = [...state.paired.where((p) => p.key != got.key), browser];
    await _setPaired(kept.length > maxPaired ? kept.sublist(kept.length - maxPaired) : kept);
    return browser;
  }

  /// Stop taking downloads from [browser]; it has to ask again.
  Future<void> forget(PairedBrowser browser) =>
      _setPaired([...state.paired.where((p) => p.key != browser.key)]);

  Future<void> _setPaired(List<PairedBrowser> paired) async {
    state = state.copyWith(paired: paired);
    rust.setCaptureKeys(engine: ref.read(engineProvider), keys: [for (final p in paired) p.key]);
    await CaptureService.save(state.config);
  }

  /// Start the engine's capture server on the configured port. The engine may
  /// fall back to a nearby port if taken; persist whatever it bound so the
  /// displayed port stays stable across restarts.
  Future<void> _start() async {
    final engine = ref.read(engineProvider);
    final dir = await ref.read(downloadDirProvider.future);
    final bound = rust.startCaptureServer(
      engine: engine,
      port: state.port,
      token: state.token,
      keys: [for (final p in state.paired) p.key],
      destDir: dir,
    );
    if (bound == 0) {
      state = state.copyWith(running: false);
      return;
    }
    state = state.copyWith(running: true, port: bound);
    await CaptureService.save(state.config);
  }

  Future<void> setEnabled(bool on) async {
    state = state.copyWith(enabled: on);
    await CaptureService.save(state.config);
    if (on) {
      await _start();
    } else {
      rust.stopCaptureServer(engine: ref.read(engineProvider));
      state = state.copyWith(running: false);
    }
  }
}

final captureProvider = NotifierProvider<CaptureNotifier, CaptureState>(CaptureNotifier.new);

/// Browsers on this machine the extension can be added to, the default first.
final browsersProvider = Provider<List<Browser>>(
  (ref) => ExtensionInstaller.available ? ExtensionInstaller.findBrowsers() : const [],
);

/// Polls live server activity (last-seen + capture count) while watched, so the
/// Settings panel can show "Browser connected". Auto-disposes when not visible.
final captureStatusProvider = StreamProvider.autoDispose<rust.CaptureStatus>((ref) async* {
  final engine = ref.watch(engineProvider);
  while (true) {
    yield rust.captureStatus(engine: engine);
    await Future<void>.delayed(const Duration(milliseconds: 1500));
  }
});

/// The browser asking to be let in, checked every second while capture runs,
/// so the app can come up and ask the user.
final capturePairAskProvider = StreamProvider<rust.CapturePairAsk?>((ref) async* {
  final engine = ref.watch(engineProvider);
  rust.CapturePairAsk? last;
  while (true) {
    final ask = ref.read(captureProvider).running ? rust.capturePairAsk(engine: engine) : null;
    if (ask?.code != last?.code) yield ask;
    last = ask;
    await Future<void>.delayed(const Duration(seconds: 1));
  }
});
