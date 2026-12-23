import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shinsoku/src/models/browser.dart';
import 'package:shinsoku/src/providers/browser_provider.dart';
import 'package:shinsoku/src/theme/app_theme.dart';
import 'package:shinsoku/src/theme/colors.dart';
import 'package:shinsoku/src/ui/browser/gallery_page.dart';
import 'package:shinsoku/src/ui/browser/media_sheet.dart';
import 'package:shinsoku/src/ui/widgets/s_btn.dart';

const _pictures = [
  SpottedMedia(url: 'https://x.org/1.jpg', kind: 'image'),
  SpottedMedia(url: 'https://x.org/2.jpg', kind: 'image'),
  SpottedMedia(url: 'https://x.org/3.jpg', kind: 'image'),
];
const _videos = [
  SpottedMedia(url: 'https://x.org/a.mp4', kind: 'video'),
  SpottedMedia(url: 'https://x.org/b.mp4', kind: 'video'),
];

class _Browser extends BrowserNotifier {
  final taken = <List<String>>[];

  @override
  BrowserState build() => const BrowserState(
    started: true,
    tabs: [
      BrowserTab(id: 't', url: 'https://x.org/', media: [..._videos, ..._pictures]),
    ],
    current: 't',
  );

  void more() => state = state.copyWith(
    tabs: [
      state.tab!.copyWith(
        media: [
          ...state.tab!.media,
          const SpottedMedia(url: 'https://x.org/4.jpg', kind: 'image'),
        ],
      ),
    ],
  );

  @override
  Future<void> downloadMany(List<SpottedMedia> media) async =>
      taken.add([for (final m in media) m.name]);
}

void main() {
  late _Browser browser;

  Future<void> pump(WidgetTester tester, {Widget? home}) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    debugThumbBuilder = (_) => const SizedBox.expand();
    debugFeedBuilder = (_, _) => const SizedBox.expand();
    addTearDown(() {
      tester.view.reset();
      debugThumbBuilder = null;
      debugFeedBuilder = null;
    });
    browser = _Browser();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [browserProvider.overrideWith(() => browser)],
        child: MaterialApp(
          theme: AppTheme.dark(SAccent.volt),
          home:
              home ??
              Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => TextButton(
                    onPressed: () => showMediaSheet(context, ref),
                    child: const Text('open'),
                  ),
                ),
              ),
        ),
      ),
    );
    if (home == null) {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Finder picture(String name) => find.bySemanticsLabel(name);
  bool enabled(WidgetTester tester, String label) => !tester
      .widget<SBtn>(find.ancestor(of: find.text(label), matching: find.byType(SBtn)))
      .disabled;

  testWidgets('pictures: all checked, then some, with the count following', (tester) async {
    await pump(tester);
    await tap(tester, find.textContaining('Pictures'));
    expect(find.textContaining('Download all'), findsNothing);
    await tap(tester, find.text('Download multiple'));

    expect(find.text('Choose pictures'), findsOneWidget);
    expect(find.text('Download (3)'), findsOneWidget);
    expect(enabled(tester, 'Check all'), isFalse);

    await tap(tester, picture('2.jpg'));
    expect(find.text('Download (2)'), findsOneWidget);
    await tap(tester, find.text('Uncheck all'));
    expect(find.text('Download (0)'), findsOneWidget);
    expect(enabled(tester, 'Download (0)'), isFalse);
    expect(enabled(tester, 'Uncheck all'), isFalse);

    // checked last to first, downloaded in the page's order
    await tap(tester, picture('3.jpg'));
    await tap(tester, picture('1.jpg'));
    await tap(tester, find.text('Download (2)'));
    expect(browser.taken, [
      ['1.jpg', '3.jpg'],
    ]);
    expect(find.text('On this page'), findsNothing);
  });

  testWidgets('videos are chosen the same way; Check all brings them back', (tester) async {
    await pump(tester);
    await tap(tester, find.text('Download multiple'));
    expect(find.text('Choose videos'), findsOneWidget);
    await tap(tester, find.text('a.mp4'));
    expect(find.text('Download (1)'), findsOneWidget);
    await tap(tester, find.text('Check all'));
    await tap(tester, find.text('Download (2)'));
    expect(browser.taken, [
      ['a.mp4', 'b.mp4'],
    ]);
  });

  testWidgets('Cancel goes back; a page still loading leaves the choice alone', (tester) async {
    await pump(tester);
    await tap(tester, find.textContaining('Pictures'));
    await tap(tester, find.text('Download multiple'));
    await tap(tester, picture('1.jpg'));
    browser.more();
    await tester.pumpAndSettle();
    expect(find.text('Download (2)'), findsOneWidget);
    expect(picture('4.jpg'), findsNothing);
    await tap(tester, find.text('Cancel'));
    expect(find.text('On this page'), findsOneWidget);
    expect(picture('4.jpg'), findsOneWidget);
    await tap(tester, find.text('Download multiple'));
    expect(find.text('Download (4)'), findsOneWidget);
    expect(browser.taken, isEmpty);
  });

  testWidgets('system back leaves the choice before the sheet', (tester) async {
    await pump(tester);
    await tap(tester, find.text('Download multiple'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('On this page'), findsOneWidget);
  });

  testWidgets('from the gallery, over everything in it', (tester) async {
    await pump(tester, home: const GalleryPage(items: [..._videos, ..._pictures]));
    await tap(tester, find.text('Download multiple'));
    expect(find.text('Choose items'), findsOneWidget);
    await tap(tester, picture('a.mp4').last);
    await tap(tester, find.text('Download (4)'));
    expect(browser.taken.single, ['b.mp4', '1.jpg', '2.jpg', '3.jpg']);
    expect(find.byType(GalleryPage), findsOneWidget);
  });
}
