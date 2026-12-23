import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shinsoku/src/models/browser.dart';
import 'package:shinsoku/src/models/download_item.dart';
import 'package:shinsoku/src/platform.dart';
import 'package:shinsoku/src/providers/browser_provider.dart';
import 'package:shinsoku/src/providers/downloads_provider.dart';
import 'package:shinsoku/src/screenshots/mock_data.dart';
import 'package:shinsoku/src/screenshots/mock_providers.dart';
import 'package:shinsoku/src/services/browser_service.dart';
import 'package:shinsoku/src/services/storage_service.dart';
import 'package:shinsoku/src/theme/app_theme.dart';
import 'package:shinsoku/src/theme/colors.dart';
import 'package:shinsoku/src/ui/browser/browser_pages.dart';
import 'package:shinsoku/src/ui/browser/browser_screen.dart';
import 'package:shinsoku/src/ui/browser/failed_page.dart';
import 'package:shinsoku/src/ui/browser/gallery_page.dart';
import 'package:shinsoku/src/ui/browser/media_sheet.dart';
import 'package:shinsoku/src/ui/mobile/mobile_shell.dart';
import 'package:shinsoku/src/ui/widgets/s_btn.dart';

/// The browser's screens over the real [BrowserNotifier], with Android's side
/// played by a mock channel.
class _Store extends BrowserStore {
  _Store(this.data);
  Map<String, dynamic> data;
  @override
  Future<Map<String, dynamic>> load() async => data;
  @override
  Future<List<Visit>> loadHistory() async => [];
  @override
  Future<void> save(Map<String, dynamic> d) async => data = d;
  @override
  Future<void> saveHistory(List<Visit> v) async {}
}

class _Downloads extends DownloadsNotifier {
  @override
  List<DownloadItem> build() => mockDownloads;
  @override
  void awaitLink(String? id) {}
  @override
  Future<String?> takeBrowserLink({
    required String url,
    String? filename,
    List<(String, String)> headers = const [],
    bool stream = false,
  }) async => null;
  @override
  Future<void> addMany({
    required List<String> urls,
    required int connections,
    List<(String, String)> headers = const [],
    bool scheduled = false,
    PickedFolder? folder,
  }) async {}
}

const _channel = MethodChannel('shinsoku/browser');

void main() {
  final calls = <MethodCall>[];
  late ProviderContainer box;

  setUpAll(() {
    debugPretendAndroid = true;
    debugPageBuilder = (_) => const ColoredBox(color: Colors.white);
    debugThumbBuilder = (_) => const SizedBox();
    debugFeedBuilder = (_, _) => const SizedBox();
  });
  tearDownAll(() {
    debugPretendAndroid = false;
    debugPageBuilder = null;
    debugThumbBuilder = null;
    debugFeedBuilder = null;
  });

  BrowserNotifier b() => box.read(browserProvider.notifier);
  BrowserState s() => box.read(browserProvider);
  Iterable<String> called(String method) =>
      calls.where((c) => c.method == method).map((c) => '${(c.arguments as Map)['url'] ?? ''}');

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  /// Opens the browser as the user does: nothing else starts it.
  Future<void> open(
    WidgetTester t, {
    Map<String, dynamic> saved = const {},
    Size size = const Size(360, 780),
  }) async {
    calls.clear();
    t.view.physicalSize = size * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (c) async {
      calls.add(c);
      return switch (c.method) {
        'passwords' => {
          'logins': [
            {'origin': 'https://a.example', 'user': 'me'},
          ],
          'never': <String>[],
        },
        'requestHeaders' => {'cookie': '', 'userAgent': 'x'},
        _ => null,
      };
    });
    // the clipboard, which otherwise never answers here
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...screenshotOverrides.skip(1),
          downloadsProvider.overrideWith(_Downloads.new),
          browserProvider.overrideWith(() => BrowserNotifier(_Store(saved))),
        ],
        child: MaterialApp(theme: AppTheme.dark(SAccent.volt), home: const MobileShell()),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    box = ProviderScope.containerOf(t.element(find.byType(MobileShell)));
    await t.tap(find.text('Browser'));
    await settle(t);
  }

  Future<void> event(WidgetTester t, String type, [Map<String, Object?> m = const {}]) async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('event', {'type': type, 'tab': s().current, ...m}),
      ),
      (_) {},
    );
    await t.pump(const Duration(milliseconds: 100));
  }

  Future<void> page(WidgetTester t, String url, {bool back = false}) async {
    await event(t, 'page', {'url': url});
    await event(t, 'state', {'url': url, 'title': 'T', 'progress': 100, 'back': back});
  }

  Future<void> push(WidgetTester t, Widget w) async {
    unawaited(
      Navigator.of(
        t.element(find.byType(MobileShell, skipOffstage: false)),
      ).push(MaterialPageRoute<void>(builder: (_) => w)),
    );
    await settle(t);
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await settle(t);
  }

  /// Lets messages and saves run out.
  Future<void> end(WidgetTester t) => t.pump(const Duration(seconds: 12));

  testWidgets('opening the browser starts it, and only the tab on show loads', (t) async {
    await open(
      t,
      saved: {
        'tabs': [
          for (var i = 0; i < 6; i++) {'url': 'https://s$i.example/', 'title': 'Site $i'},
        ],
        'current': 3,
      },
    );
    expect(s().started, isTrue);
    expect(called('open'), ['https://s3.example/']);
    expect(s().tabs.first.shownTitle, 'Site 0');

    b().select(s().tabs.first.id);
    await settle(t);
    expect(called('open'), ['https://s3.example/', 'https://s0.example/']);
    // and once only
    b().select(s().tabs[3].id);
    await settle(t);
    expect(called('open'), hasLength(2));
    await end(t);
  });

  testWidgets('back in a tab a link opened closes it and returns to the one it came from', (
    t,
  ) async {
    await open(t);
    await page(t, 'https://a.example/');
    final first = s().current;
    await event(t, 'newTab', {'url': 'https://b.example/', 'incognito': false});
    await page(t, 'https://b.example/');
    expect(s().tabs, hasLength(2));

    await back(t);
    expect(s().tabs, hasLength(1));
    expect(s().current, first);
    expect(find.byType(BrowserScreen), findsOneWidget);
    // with nowhere left to go, it leaves the browser
    await back(t);
    expect(find.byType(BrowserScreen), findsNothing);
    await end(t);
  });

  testWidgets('waiting for a new link leaves room for what the page asks', (t) async {
    await open(t);
    await page(t, 'https://a.example/');
    unawaited(b().relink(id: 'x', name: 'file.iso', page: 'https://a.example/f'));
    await settle(t);
    expect(find.text('Get a new link for file.iso'), findsOneWidget);

    b().startFind();
    await t.pump();
    expect(find.text('Find on page'), findsOneWidget);
    expect(find.byTooltip('Stop waiting'), findsOneWidget);
    b().stopFind();

    b().startPicking();
    await event(t, 'picked', {'selector': 'div', 'label': 'div'});
    expect(find.text('Hide'), findsOneWidget);
    b().cancelPicking();

    await event(t, 'logins', {
      'origin': 'https://a.example',
      'users': ['me'],
    });
    expect(find.text('Fill'), findsOneWidget);
    await end(t);
  });

  testWidgets('what a page asked about goes when the page does', (t) async {
    await open(t);
    await page(t, 'https://a.example/');
    await event(t, 'popup', {'url': 'https://ads.example/'});
    expect(find.text('Pop-up blocked'), findsOneWidget);
    await page(t, 'https://b.example/');
    expect(find.text('Pop-up blocked'), findsNothing);

    await event(t, 'logins', {
      'origin': 'https://b.example',
      'users': ['me'],
    });
    expect(find.text('Sign in as me'), findsOneWidget);
    await page(t, 'https://c.example/');
    expect(find.text('Sign in as me'), findsNothing);
    await end(t);
  });

  testWidgets('a page that can’t be opened says why, and tries again', (t) async {
    await open(t);
    await page(t, 'https://a.example/');
    await event(t, 'failed', {'url': 'https://b.example/x', 'kind': 'host'});
    // Android's own error page reports itself too, and doesn't show through
    await event(t, 'state', {'url': 'https://b.example/x', 'title': 'Webpage not available'});
    expect(find.text('Can’t find b.example'), findsOneWidget);
    expect(s().tab?.shownTitle, isNot(contains('Webpage')));

    await t.tap(find.text('Try again'));
    await t.pump();
    expect(called('load'), ['https://b.example/x']);
    expect(find.byType(FailedPage), findsNothing);
    await end(t);
  });

  testWidgets('a site’s login box is asked for, and answered', (t) async {
    await open(t);
    await page(t, 'https://router.example/');
    await event(t, 'auth', {
      'asked': 'q',
      'host': 'router.example',
      'secure': true,
      'again': false,
    });
    await settle(t);
    expect(find.text('Sign in to router.example'), findsOneWidget);
    final fields = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
    await t.enterText(fields.first, 'admin');
    await t.enterText(fields.last, 'pass');
    await t.tap(find.text('Sign in'));
    await settle(t);
    final answer = calls.singleWhere((c) => c.method == 'authAnswer').arguments as Map;
    expect((answer['asked'], answer['user'], answer['password']), ('q', 'admin', 'pass'));
    await end(t);
  });

  testWidgets('the address bar clears as you type, and back leaves it before the page', (t) async {
    await open(t);
    final clear = find.bySemanticsLabel('Clear');
    await t.tap(find.byType(TextField));
    await t.pump();
    expect(clear, findsNothing);
    await t.enterText(find.byType(TextField), 'example');
    await t.pump();
    expect(clear, findsOneWidget);
    expect(t.getSize(clear).shortestSide, greaterThanOrEqualTo(touchTarget));
    await t.tap(clear);
    await t.pump();
    expect(clear, findsNothing);

    await page(t, 'https://a.example/', back: true);
    await t.enterText(find.byType(TextField), 'other');
    calls.clear();
    await back(t);
    expect(calls.map((c) => c.method), isNot(contains('back')));
    expect(find.text('https://a.example/', findRichText: true), findsWidgets);
    await back(t);
    expect(calls.map((c) => c.method), contains('back'));
    await end(t);
  });

  test('a long address shows whose site it is', () {
    bool fits(String text) => text.length <= 20;
    expect(shownHost('example.org', fits), 'example.org');
    expect(shownHost('accounts.bank.example.phish.example', fits), '…phish.example');
  });

  test('an address for a list gets its https, and anything else is refused', () {
    expect(fetchAddress(' example.com/list.txt '), 'https://example.com/list.txt');
    expect(fetchAddress('http://example.com/a'), 'http://example.com/a');
    for (final no in ['', 'my list', 'list', 'example.']) {
      expect(fetchAddress(no), isNull, reason: no);
    }
  });

  testWidgets('a filter list’s address is finished, or its problem said', (t) async {
    await open(t);
    await push(t, const FilterListsPage());
    final before = s().lists.length;
    await t.tap(find.text('Add'));
    await settle(t);
    await t.tap(find.text('Add').last);
    await t.pump();
    expect(find.textContaining('Type the address'), findsOneWidget);
    await t.enterText(find.byType(TextField).last, 'example.com/list.txt');
    await t.tap(find.text('Add').last);
    await settle(t);
    expect(s().lists, hasLength(before + 1));
    expect(s().lists.last.url, 'https://example.com/list.txt');
    await end(t);
  });

  testWidgets('unsaved rules and scripts aren’t dropped without asking', (t) async {
    await open(t);
    for (final editor in [const OwnRulesPage(), const ScriptEditor()]) {
      await push(t, editor);
      await t.enterText(find.byType(TextField).last, '||ads.example^');
      await t.pump();
      await back(t);
      expect(find.text('Leave without saving?'), findsOneWidget);
      await t.tap(find.text('Keep editing'));
      await settle(t);
      expect(find.text('||ads.example^'), findsOneWidget);
      // the page's own back button asks as well
      await t.tap(find.byTooltip('Back').last);
      await settle(t);
      await t.tap(find.text('Leave'));
      await settle(t);
      expect(find.byType(editor.runtimeType), findsNothing);
    }
    // saving leaves without a question
    await push(t, const OwnRulesPage());
    await t.enterText(find.byType(TextField).last, '||ads.example^');
    await t.pump();
    await t.tap(find.text('Save'));
    await settle(t);
    expect(find.byType(OwnRulesPage), findsNothing);
    expect(s().userRules, '||ads.example^');
    await end(t);
  });

  testWidgets('a password is deleted only once that’s confirmed', (t) async {
    await open(t);
    await push(t, const PasswordsPage());
    await t.tap(find.text('a.example'));
    await settle(t);
    await t.tap(find.text('Delete'));
    await settle(t);
    expect(find.text('Delete this password?'), findsOneWidget);
    expect(called('removePassword'), isEmpty);
    await t.tap(find.text('Delete'));
    await settle(t);
    expect(called('removePassword'), hasLength(1));
    await end(t);
  });

  testWidgets('closing every tab can be undone', (t) async {
    await open(
      t,
      saved: {
        'tabs': [
          for (var i = 0; i < 4; i++) {'url': 'https://s$i.example/'},
        ],
        'current': 1,
      },
    );
    await t.tap(find.byTooltip('Tabs'));
    await settle(t);
    await t.tap(find.byTooltip('More').last);
    await settle(t);
    await t.tap(find.text('Close all tabs'));
    await settle(t);
    expect(find.text('Closed 4 tabs'), findsOneWidget);
    expect(s().tabs.single.url, isEmpty);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(s().tabs.map((x) => x.url), [for (var i = 0; i < 4; i++) 'https://s$i.example/']);
    await end(t);
  });

  testWidgets('the whole menu is in reach, and says what it did', (t) async {
    await open(t);
    await page(t, 'https://a.example/');
    for (final (what, said) in [('Bookmark', 'Bookmarked'), ('Copy link', 'Link copied')]) {
      await t.tap(find.byTooltip('Menu'));
      await settle(t);
      expect(t.getRect(find.text('Browser settings')).bottom, lessThan(780));
      await t.tap(find.text(what));
      await settle(t);
      expect(find.widgetWithText(SnackBar, said), findsOneWidget);
    }
    await end(t);
  });

  testWidgets('a bookmark removed from the list can be put back', (t) async {
    await open(
      t,
      saved: {
        'bookmarks': [
          {'u': 'https://a.example/', 't': 'A'},
          {'u': 'https://b.example/', 't': 'B'},
        ],
      },
    );
    await push(t, const BookmarksPage());
    await t.tap(find.byTooltip('More').first);
    await settle(t);
    await t.tap(find.text('Remove bookmark'));
    await settle(t);
    expect(s().bookmarks.map((m) => m.title), ['B']);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(s().bookmarks.map((m) => m.title), ['A', 'B']);
    await end(t);
  });

  testWidgets('the gallery’s message leaves Download in reach', (t) async {
    await open(t);
    await page(t, 'https://a.example/');
    await push(
      t,
      GalleryPage(
        items: [
          for (var i = 0; i < 3; i++) SpottedMedia(url: 'https://a.example/$i.jpg', kind: 'image'),
        ],
      ),
    );
    final download = find.widgetWithText(SBtn, 'Download');
    await t.tap(download);
    await settle(t);
    expect(find.text('Downloading 1 file'), findsOneWidget);
    expect(download.hitTestable(), findsOneWidget);
    await end(t);
  });

  testWidgets('the media sheet says when the page has nothing left', (t) async {
    await open(t);
    await page(t, 'https://a.example/');
    await event(t, 'media', {
      'items': [
        {'url': 'https://a.example/hls/master.m3u8', 'kind': 'stream'},
      ],
    });
    await t.tap(find.byTooltip('Video and pictures on this page'));
    await settle(t);
    // a stream goes by the page's title
    expect(find.text('T'), findsOneWidget);
    await event(t, 'media', {'items': <Object>[]});
    expect(find.text('Nothing on this page any more'), findsOneWidget);
    await end(t);
  });

  testWidgets('a file only the page has is refused in words', (t) async {
    await open(t);
    await page(t, 'https://a.example/');
    await event(t, 'download', {'url': 'blob:https://a.example/1234', 'name': 'a.pdf'});
    await settle(t);
    expect(find.textContaining('exists only inside the page'), findsOneWidget);
    await end(t);
  });
}
