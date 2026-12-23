import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shinsoku/src/models/browser.dart';
import 'package:shinsoku/src/platform.dart';
import 'package:shinsoku/src/providers/browser_provider.dart';
import 'package:shinsoku/src/providers/capture_provider.dart';
import 'package:shinsoku/src/providers/version_provider.dart';
import 'package:shinsoku/src/screenshots/mock_providers.dart';
import 'package:shinsoku/src/theme/app_theme.dart';
import 'package:shinsoku/src/theme/colors.dart';
import 'package:shinsoku/src/theme/text_styles.dart';
import 'package:shinsoku/src/ui/browser/browser_screen.dart';
import 'package:shinsoku/src/ui/desktop/desktop_shell.dart';
import 'package:shinsoku/src/ui/mobile/mobile_shell.dart';
import 'package:shinsoku/src/ui/widgets/s_btn.dart';
import 'package:shinsoku/src/ui/widgets/whats_new_bar.dart';

/// Says it was just updated when told to.
class _Update extends UpdateNotifier {
  @override
  UpdateState build() => const UpdateState(current: '0.9.2');

  void updated() => state = const UpdateState(current: '0.9.2', newIn: '0.9.2', justUpdated: true);

  @override
  void ackJustUpdated() => state = const UpdateState(current: '0.9.2', newIn: '0.9.2');

  @override
  Future<void> check() async {}
}

class _Browser extends BrowserNotifier {
  @override
  BrowserState build() => const BrowserState(
    started: true,
    tabs: [BrowserTab(id: 't', url: 'https://example.com/')],
    current: 't',
  );

  @override
  Future<void> start() async {}
}

double _contrast(Color a, Color b) {
  final l = [a.computeLuminance(), b.computeLuminance()]..sort();
  return (l[1] + 0.05) / (l[0] + 0.05);
}

void main() {
  final bar = find.byType(SnackBar);

  // the test font's square letters make everything wider than it ever is
  setUpAll(() async {
    for (final (family, file) in [
      (kFontUi, 'SpaceGrotesk'),
      (kFontHead, 'SpaceGrotesk'),
      (kFontMono, 'JetBrainsMono'),
    ]) {
      final bytes = File('fonts/$file-Variable.ttf').readAsBytesSync();
      await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    }
  });

  for (final (name, theme) in [
    ('dark', AppTheme.dark(SAccent.volt)),
    ('pure black', AppTheme.dark(SAccent.volt, pureBlack: true)),
    ('light', AppTheme.light(SAccent.volt)),
  ]) {
    testWidgets('What’s new reads at 4.5:1 or better in $name', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => ScaffoldMessenger.of(
                  context,
                ).showSnackBar(whatsNewBar(version: '0.9.2', onOpen: () {})),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      // the colour each text is drawn in, on the nearest ground drawn under it
      double measured(String text) {
        final style = tester
            .widget<RichText>(find.descendant(of: find.text(text), matching: find.byType(RichText)))
            .text
            .style!;
        final ground = tester
            .widgetList<Material>(
              find.ancestor(of: find.text(text), matching: find.byType(Material)),
            )
            .map((m) => m.color)
            .firstWhere((c) => c != null && c.a == 1)!;
        expect(style.color!.a, 1);
        return _contrast(style.color!, ground);
      }

      expect(measured('What’s new'), greaterThanOrEqualTo(4.5));
      expect(measured('Shinsoku is now 0.9.2'), greaterThanOrEqualTo(4.5));
    });
  }

  testWidgets('a primary button’s label reads on every part of the gradient', (tester) async {
    for (final theme in [AppTheme.dark(SAccent.volt), AppTheme.light(SAccent.volt)]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: SBtn(kind: BtnKind.primary, onPressed: () {}, child: const Text('Download (3)')),
        ),
      );
      await tester.pumpAndSettle();
      final label = tester.widget<RichText>(
        find.descendant(of: find.text('Download (3)'), matching: find.byType(RichText)),
      );
      for (final part in SAccent.volt.fill) {
        expect(_contrast(label.text.style!.color!, part), greaterThanOrEqualTo(4.5));
      }
    }
  });

  group('stays clear of the navigation', () {
    late _Update update;

    Future<void> pump(WidgetTester tester, Size size, Widget home, {bool phone = false}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final name in [
        'window_manager',
        'tray_manager',
        'shinsoku/notices',
        'shinsoku/instance',
      ]) {
        final channel = MethodChannel(name);
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method.startsWith('is') ? false : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      debugPretendAndroid = phone;
      debugPageBuilder = (_) => const SizedBox.expand();
      addTearDown(() {
        debugPretendAndroid = false;
        debugPageBuilder = null;
      });
      update = _Update();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...screenshotOverrides,
            capturePairAskProvider.overrideWith((ref) => Stream.value(null)),
            appVersionProvider.overrideWith((ref) async => '0.9.2'),
            updateProvider.overrideWith(() => update),
            browserProvider.overrideWith(_Browser.new),
          ],
          child: MaterialApp(theme: AppTheme.dark(SAccent.volt), home: home),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> show(WidgetTester tester) async {
      update.updated();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(bar, findsOneWidget);
    }

    for (final width in [360.0, 412.0]) {
      testWidgets('on a phone $width wide, over the tabs', (tester) async {
        await pump(tester, Size(width, 780), const MobileShell(), phone: true);
        await show(tester);
        final panel = tester.getRect(
          find.descendant(of: bar, matching: find.byType(Material)).first,
        );
        for (final tab in ['Downloading', 'Completed', 'Browser']) {
          expect(panel.overlaps(tester.getRect(find.text(tab).last)), isFalse, reason: tab);
        }
        expect(panel.bottom, lessThanOrEqualTo(780 - 68));
        expect(panel.height, lessThan(64), reason: 'one line');
      });
    }

    testWidgets('on a phone, over the browser’s own bar too', (tester) async {
      await pump(tester, const Size(360, 780), const MobileShell(), phone: true);
      await tester.tap(find.text('Browser'));
      await tester.pump(const Duration(seconds: 1));
      await show(tester);
      final panel = tester.getRect(find.descendant(of: bar, matching: find.byType(Material)).first);
      expect(panel.bottom, lessThanOrEqualTo(tester.getRect(find.byType(BrowserToolBar)).top));
      // still there to use
      await tester.tap(find.byTooltip('Menu'));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('New private tab'), findsOneWidget);
    });

    for (final size in [const Size(1240, 800), const Size(900, 600)]) {
      testWidgets('on desktop at $size, beside the sidebar', (tester) async {
        await pump(tester, size, const DesktopShell());
        await show(tester);
        final panel = tester.getRect(
          find.descendant(of: bar, matching: find.byType(Material)).first,
        );
        expect(panel.left, greaterThanOrEqualTo(232), reason: 'the sidebar');
        expect(panel.bottom, lessThanOrEqualTo(size.height - 30), reason: 'the status bar');
      });
    }

    testWidgets('and closes on its own', (tester) async {
      await pump(tester, const Size(360, 780), const MobileShell(), phone: true);
      await show(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      expect(bar, findsNothing);
    });
  });

  test('contrast is worked out as WCAG does', () {
    expect(_contrast(Colors.black, Colors.white), closeTo(21, 0.01));
    expect(math.max(1, _contrast(Colors.white, Colors.white)), 1);
  });
}
