import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/tray_service.dart';
import 'settings_provider.dart';

/// Whether this system has the quick add key: Windows only. Swapped out by
/// tests.
final quickAddSupportedProvider = Provider<bool>((ref) => Platform.isWindows);

/// The quick add key, held while Settings has it on: true once it is held,
/// false when another app holds it already, null while it is off or not held
/// yet.
class QuickAddKeyNotifier extends Notifier<bool?> {
  @override
  bool? build() {
    final on = ref.watch(settingsProvider.select((s) => s.quickAddKey));
    if (ref.watch(quickAddSupportedProvider)) _hold(on);
    return null;
  }

  Future<void> _hold(bool on) async {
    final held = await TrayService.instance.setQuickAddKey(on);
    if (on && ref.mounted) state = held;
  }
}

final quickAddKeyProvider = NotifierProvider<QuickAddKeyNotifier, bool?>(QuickAddKeyNotifier.new);
