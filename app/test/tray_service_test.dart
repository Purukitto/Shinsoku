// The Linux tray has no hover text; there the progress heads the menu instead.
@TestOn('!linux')
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/models/progress_summary.dart';
import 'package:shinsoku/src/services/tray_service.dart';

const _mb = 1024 * 1024;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hovering the tray shows progress, then just the name once idle', () async {
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('tray_manager'), (call) async {
      calls.add(call);
      return null;
    });
    final tray = TrayService.instance;
    await tray.init();
    calls.clear();

    tray.show(
      const ProgressSummary(
        active: 1,
        running: 1,
        downloadedBytes: 45 * _mb,
        totalBytes: 100 * _mb,
        speedBps: 5 * _mb,
        name: 'ubuntu.iso',
      ),
    );
    tray.show(
      ProgressSummary(
        active: 1,
        running: 1,
        downloadedBytes: 0,
        totalBytes: 100 * _mb,
        speedBps: _mb,
        name: '${'a' * 80}.iso',
      ),
    );
    tray.clear();

    final tips = [
      for (final c in calls)
        if (c.method == 'setToolTip') (c.arguments as Map)['toolTip'] as String,
    ];
    expect(tips, [
      'Shinsoku — ubuntu.iso\n45.0% · 5.0 MB/s · 11s left',
      'Shinsoku — ${'a' * 59}…\n0.0% · 1.0 MB/s · 1m 40s left',
      'Shinsoku',
    ]);
  });

  test('the quick add key brings the window up, then runs quick add', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final window = <String>[];
    messenger.setMockMethodCallHandler(const MethodChannel('tray_manager'), (_) async => null);
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (call) async {
      window.add(call.method);
      return call.method.startsWith('is') ? false : null;
    });
    final asked = <Object?>[];
    messenger.setMockMethodCallHandler(const MethodChannel('shinsoku/instance'), (call) async {
      asked.add(call.arguments);
      return call.method == 'quickAddKey' && call.arguments == true;
    });
    final tray = TrayService.instance;
    await tray.init();
    var added = 0;
    tray.onQuickAdd = () => added++;

    expect(await tray.setQuickAddKey(true), isTrue);
    expect(await tray.setQuickAddKey(false), isFalse);
    expect(asked, [true, false]);

    // the runner's message on a key press
    await messenger.handlePlatformMessage(
      'shinsoku/instance',
      const StandardMethodCodec().encodeMethodCall(const MethodCall('quickAdd')),
      (_) {},
    );
    expect(window, containsAllInOrder(['show', 'focus']));
    expect(added, 1);
    tray.onQuickAdd = null;
  });
}
