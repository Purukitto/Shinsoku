import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shinsoku/src/platform.dart';
import 'package:shinsoku/src/providers/downloads_provider.dart';
import 'package:shinsoku/src/screenshots/mock_data.dart';
import 'package:shinsoku/src/screenshots/mock_providers.dart';
import 'package:shinsoku/src/theme/app_theme.dart';
import 'package:shinsoku/src/theme/colors.dart';
import 'package:shinsoku/src/theme/text_styles.dart';
import 'package:shinsoku/src/ui/desktop/modals/add_modal.dart';
import 'package:shinsoku/src/ui/desktop/screens/completed_screen.dart';
import 'package:shinsoku/src/ui/mobile/mobile_shell.dart';
import 'package:shinsoku/src/ui/widgets/s_btn.dart';
import 'package:shinsoku/src/ui/widgets/s_toggle.dart';
import 'package:shinsoku/src/ui/widgets/segmented_control.dart';

/// Screens at the sizes and text sizes people use them at.
void main() {
  // the test font's letters are squares, twice as wide as any real ones: the
  // bundled fonts stand in for the system's too
  setUpAll(() async {
    Future<ByteData> read(String f) async =>
        ByteData.sublistView(await File('fonts/$f-Variable.ttf').readAsBytes());
    for (final (family, file) in [
      (kFontHead, 'SpaceGrotesk'),
      (kFontMono, 'JetBrainsMono'),
      (kFontUi, 'SpaceGrotesk'),
    ]) {
      await (FontLoader(family)..addFont(read(file))).load();
    }
  });
  setUp(
    () => completedDownloads
      ..clear()
      ..addAll(mockCompleted),
  );
  tearDown(() {
    completedDownloads.clear();
    debugPretendAndroid = false;
  });

  Future<void> show(WidgetTester t, Widget home, Size size, {double text = 1}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: screenshotOverrides,
        child: MaterialApp(
          theme: AppTheme.dark(SAccent.volt),
          builder: (_, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: text,
            maxScaleFactor: text,
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 500));
  }

  for (final (width, columns) in [
    (668.0, <String>[]),
    (800.0, ['Checksum']),
    (1000.0, ['Checksum', 'Average']),
  ]) {
    testWidgets('Completed keeps the names readable $width wide', (t) async {
      await show(t, const Scaffold(body: CompletedScreen()), Size(width, 600));
      final name = find.text(mockCompleted.first.name);
      expect(t.getSize(name).width, greaterThan(120));
      for (final c in ['Checksum', 'Average']) {
        expect(find.text(c), columns.contains(c) ? findsOneWidget : findsNothing, reason: c);
      }
    });
  }

  for (final text in [1.0, 1.3, 2.0]) {
    testWidgets('a phone’s lists fit with text at $text×', (t) async {
      debugPretendAndroid = true;
      await show(t, const MobileShell(), const Size(360, 780), text: text);
      // an overflow fails the test by itself
      for (final l in ['Completed', 'Browser', 'Settings']) {
        final label = t.getRect(find.text(l));
        expect(label.width, lessThanOrEqualTo(90), reason: l);
        expect(label.bottom, lessThan(780), reason: l);
      }
      await t.tap(find.text('Completed'));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.byType(CompletedScreen), findsOneWidget);
    });
  }

  testWidgets('controls answer to a finger on a phone, and keep their size on desktop', (t) async {
    final controls = Scaffold(
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SBtn(size: BtnSize.sm, onPressed: () {}, child: const Text('A')),
          SBtn(kind: BtnKind.primary, onPressed: () {}, child: const Text('A')),
          SIconBtn(icon: Icons.add, onPressed: () {}),
          SToggle(value: true, onChanged: (_) {}),
          SSegmented<int>(
            value: 0,
            onChanged: (_) {},
            options: const [
              SOption(value: 0, label: 'A'),
              SOption(value: 1, label: 'B'),
            ],
          ),
        ],
      ),
    );
    List<Size> sizes() => [
      for (final type in [SBtn, SIconBtn, SToggle])
        for (final e in find.byType(type).evaluate()) e.size!,
      t.getSize(find.byType(SSegmented<int>)),
    ];
    await show(t, controls, const Size(360, 780));
    for (final s in sizes()) {
      expect(s.shortestSide, greaterThanOrEqualTo(touchTarget));
    }
    await show(t, controls, const Size(1240, 800));
    expect(sizes().map((s) => s.height), [32, 36, 34, 26, isNot(greaterThan(40))]);
  });

  testWidgets('the Add dialog says why it can’t take a link', (t) async {
    await show(
      t,
      Scaffold(
        body: AddDownloadModal(
          onStart:
              ({
                required url,
                required connections,
                required headers,
                expectedChecksum,
                required scheduled,
                required saveAs,
              }) {},
          onStartStream:
              ({required url, required headers, title, required scheduled, required saveAs}) {},
        ),
      ),
      const Size(900, 700),
    );
    final link = find.byType(TextField).first;
    for (final (typed, said) in [
      ('blob:https://a.example/1', 'exists only inside the web page'),
      ('magnet:?xt=urn', 'not magnet: ones'),
      ('example.com:8080/a', 'Awaiting a valid link'),
      ('http', 'Awaiting a valid link'),
    ]) {
      await t.enterText(link, typed);
      await t.pump();
      expect(find.textContaining(said), findsOneWidget, reason: typed);
    }
  });
}
