import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A short line of news for the desktop status bar, such as "Link copied";
/// null when there is none. Each lasts a few seconds.
class BarToastNotifier extends Notifier<String?> {
  Timer? _timer;

  @override
  String? build() {
    ref.onDispose(() => _timer?.cancel());
    return null;
  }

  void say(String text) {
    _timer?.cancel();
    state = text;
    _timer = Timer(const Duration(seconds: 3), () => state = null);
  }
}

final barToastProvider = NotifierProvider<BarToastNotifier, String?>(BarToastNotifier.new);
