import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/models/browser.dart';
import 'package:shinsoku/src/models/download_item.dart';
import 'package:shinsoku/src/models/progress_summary.dart';
import 'package:shinsoku/src/providers/browser_provider.dart';
import 'package:shinsoku/src/providers/downloads_provider.dart';
import 'package:shinsoku/src/services/browser_service.dart';
import 'package:shinsoku/src/services/storage_service.dart';
import 'package:shinsoku/src/ui/widgets/folder_row.dart';

/// Keeps what the browser saves in memory.
class _MemStore extends BrowserStore {
  Map<String, dynamic> data = {};
  List<Visit> history = [];

  @override
  Future<Map<String, dynamic>> load() async => data;

  @override
  Future<List<Visit>> loadHistory() async => history;

  @override
  Future<void> save(Map<String, dynamic> d) async => data = d;

  @override
  Future<void> saveHistory(List<Visit> v) async => history = v;
}

class _Downloads extends DownloadsNotifier {
  final waits = <String?>[];

  @override
  List<DownloadItem> build() => const [];

  @override
  void awaitLink(String? id) => waits.add(id);
}

const _browser = MethodChannel('shinsoku/browser');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('address bar', () {
    test('addresses go, anything else is searched', () {
      const e = SearchEngine.duckduckgo;
      expect(addressFor('example.com', e), 'https://example.com');
      expect(addressFor('sub.example.co.uk/a?b=1', e), 'https://sub.example.co.uk/a?b=1');
      expect(addressFor('http://x.org', e), 'http://x.org');
      expect(addressFor('localhost:8080/x', e), 'http://localhost:8080/x');
      expect(addressFor('192.168.1.1', e), 'http://192.168.1.1');
      expect(addressFor('linux iso', e), 'https://duckduckgo.com/?q=linux+iso');
      expect(addressFor('file.zip', SearchEngine.google), 'https://file.zip');
      expect(addressFor('what', SearchEngine.google), 'https://www.google.com/search?q=what');
      expect(addressFor('  ', e), '');
    });

    test('hosts lose www', () {
      expect(hostOf('https://www.example.com/x'), 'example.com');
      expect(hostOf('nonsense'), '');
    });
  });

  group('userscripts', () {
    const code = '''// ==UserScript==
// @name         Wide pages
// @description  Makes pages wide
// @match        *://*.example.com/*
// @match        https://news.site/articles/*
// @exclude      *://*.example.com/login*
// @run-at       document-start
// ==/UserScript==
document.body.style.maxWidth = 'none';
''';

    test('the header block is read', () {
      final m = ScriptMeta.parse(code);
      expect(m.name, 'Wide pages');
      expect(m.description, 'Makes pages wide');
      expect(m.matches, hasLength(2));
      expect(m.excludes, ['*://*.example.com/login*']);
      expect(m.runAt, 'document-start');
    });

    test('its pattern runs on the pages it names and no others', () {
      final re = RegExp(ScriptMeta.parse(code).pattern);
      expect(re.hasMatch('https://example.com/a'), isTrue);
      expect(re.hasMatch('http://www.example.com/a/b?c'), isTrue);
      expect(re.hasMatch('https://example.com/login?next=/'), isFalse);
      expect(re.hasMatch('https://news.site/articles/1'), isTrue);
      expect(re.hasMatch('https://news.site/other'), isFalse);
      expect(re.hasMatch('https://notexample.com/a'), isFalse);
      expect(re.hasMatch('https://example.com.evil.net/a'), isFalse);
    });

    test('no @match runs everywhere; @include globs and regexes work', () {
      expect(
        RegExp(
          ScriptMeta.parse('// ==UserScript==\n// ==/UserScript==').pattern,
        ).hasMatch('https://a.b/'),
        isTrue,
      );
      expect(ScriptMeta.parse('x').name, 'Untitled script');
      final re = RegExp(
        ScriptMeta.parse(
          '// ==UserScript==\n// @include http*://a.com/*\n// @include /^https://b\\.com/x/\n// ==/UserScript==',
        ).pattern,
      );
      expect(re.hasMatch('https://a.com/q'), isTrue);
      expect(re.hasMatch('https://b.com/x1'), isTrue);
      expect(re.hasMatch('https://c.com/'), isFalse);
    });
  });

  test('pictures and posters come with their sizes', () {
    final pic = SpottedMedia.fromMap({
      'url': 'https://img.x/a/photo.jpg',
      'kind': 'image',
      'w': 1920,
      'h': 1080,
    });
    expect(pic.image, isTrue);
    expect(pic.thumb, pic.url);
    expect(pic.size, '1920 × 1080');
    expect(pic.kindLabel, 'Picture');
    final clip = SpottedMedia.fromMap({
      'url': 'https://v.x/c.mp4',
      'kind': 'video',
      'poster': 'https://v.x/c.jpg',
    });
    expect(clip.thumb, 'https://v.x/c.jpg');
    expect(clip.size, isNull);
    expect(clip.toMap(), {
      'url': 'https://v.x/c.mp4',
      'kind': 'video',
      'poster': 'https://v.x/c.jpg',
    });
    expect(const SpottedMedia(url: 'https://x/%E0%A4', kind: 'image').name, '%E0%A4');
  });

  test('spotted media are named by their file', () {
    const m = SpottedMedia(url: 'https://cdn.x/v/My%20clip.mp4?t=1', kind: 'video');
    expect(m.name, 'My clip.mp4');
    expect(m.kindLabel, 'Video');
    expect(const SpottedMedia(url: 'https://cdn.x/', kind: 'stream').name, 'cdn.x');
  });

  group('browser state', () {
    late ProviderContainer container;
    late _MemStore store;
    late _Downloads downloads;
    final calls = <MethodCall>[];

    Future<void> event(Map<String, Object?> e) async {
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        'shinsoku/browser',
        const StandardMethodCodec().encodeMethodCall(MethodCall('event', e)),
        (_) {},
      );
    }

    setUp(() {
      calls.clear();
      store = _MemStore();
      downloads = _Downloads();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _browser,
        (call) async {
          calls.add(call);
          return switch (call.method) {
            'capabilities' => {'privateProfiles': true},
            'loadFilters' => 10,
            'filters' => {
              'easylist': {'fetched': 5, 'error': null},
              'rules': 42,
            },
            'requestHeaders' => {'cookie': 'a=1', 'userAgent': 'UA'},
            _ => null,
          };
        },
      );
      container = ProviderContainer(
        overrides: [
          browserProvider.overrideWith(() => BrowserNotifier(store)),
          downloadsProvider.overrideWith(() => downloads),
        ],
      );
      BrowserChannel.events; // listens
    });

    tearDown(() {
      container.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        _browser,
        null,
      );
    });

    BrowserNotifier b() => container.read(browserProvider.notifier);
    BrowserState s() => container.read(browserProvider);

    test('starts with one new tab and hands over the settings', () async {
      await b().start();
      expect(s().tabs, hasLength(1));
      expect(s().tab!.url, '');
      final settings = calls.firstWhere((c) => c.method == 'settings').arguments as Map;
      expect(settings['blocking'], isTrue);
      expect(settings['dns'], {'mode': 'off', 'server': ''});
      expect(calls.where((c) => c.method == 'open'), hasLength(1));
    });

    test('reopens the tabs left open, not private ones', () async {
      await b().start();
      await b().newTab(url: 'https://a.com/');
      await b().newTab(url: 'https://secret.com/', incognito: true);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      final tabs = store.data['tabs'] as List;
      expect(tabs.map((t) => (t as Map)['url']), ['', 'https://a.com/']);
    });

    test('what a tab reports, and the pages it visits', () async {
      await b().start();
      final id = s().current!;
      await event({
        'type': 'state',
        'tab': id,
        'url': 'https://x.com/',
        'title': 'X',
        'progress': 40,
        'back': true,
        'blocked': 3,
      });
      expect(s().tab!.url, 'https://x.com/');
      expect(s().tab!.loading, isTrue);
      expect(s().tab!.blocked, 3);
      await event({'type': 'visited', 'tab': id, 'url': 'https://x.com/', 'title': 'X'});
      await event({'type': 'visited', 'tab': id, 'url': 'https://x.com/', 'title': 'X again'});
      expect(s().history, hasLength(1));
      expect(s().history.first.title, 'X again');
      await event({
        'type': 'media',
        'tab': id,
        'items': [
          {'url': 'https://x.com/a.m3u8', 'kind': 'stream'},
        ],
      });
      expect(s().tab!.media.single.stream, isTrue);
    });

    test('a caught download carries the page’s cookie, page and browser', () async {
      await b().start();
      final got = <BrowserDownload>[];
      final sub = b().downloads.listen(got.add);
      await event({
        'type': 'download',
        'tab': s().current,
        'url': 'https://dl.x.com/f.zip',
        'name': 'f.zip',
        'mime': 'application/zip',
        'cookie': 's=1',
        'referer': 'https://x.com/page',
        'userAgent': 'Mozilla',
      });
      await Future<void>.delayed(Duration.zero);
      expect(got.single.name, 'f.zip');
      expect(got.single.headers, [
        ('Cookie', 's=1'),
        ('Referer', 'https://x.com/page'),
        ('User-Agent', 'Mozilla'),
      ]);
      expect(got.single.stream, isFalse);
      await sub.cancel();
    });

    test('every picture goes as one batch, with the page as referrer', () async {
      await b().start();
      await event({'type': 'state', 'tab': s().current, 'url': 'https://pics.example/gallery'});
      final got = <BrowserDownload>[];
      final sub = b().downloads.listen(got.add);
      await b().downloadMany(const [
        SpottedMedia(url: 'https://cdn.example/1.jpg', kind: 'image'),
        SpottedMedia(url: 'https://cdn.example/2.jpg', kind: 'image'),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(got.single.urls, ['https://cdn.example/1.jpg', 'https://cdn.example/2.jpg']);
      expect(got.single.headers, [
        ('Cookie', 'a=1'),
        ('Referer', 'https://pics.example/gallery'),
        ('User-Agent', 'UA'),
      ]);
      // one site's cookie never goes to another
      await b().downloadMany(const [
        SpottedMedia(url: 'https://cdn.example/1.jpg', kind: 'image'),
        SpottedMedia(url: 'https://other.example/2.jpg', kind: 'image'),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(got.last.headers.map((h) => h.$1), ['Referer', 'User-Agent']);
      await sub.cancel();
    });

    test('the gallery says which item is on screen', () async {
      await b().start();
      final at = <int>[];
      final sub = b().viewerAt.listen(at.add);
      await event({'type': 'viewer', 'at': 3});
      await Future<void>.delayed(Duration.zero);
      expect(at, [3]);
      await sub.cancel();
    });

    test('hiding an element keeps it hidden on that site', () async {
      await b().start();
      await event({'type': 'state', 'tab': s().current, 'url': 'https://www.news.com/a'});
      b().startPicking();
      await event({'type': 'picked', 'tab': s().current, 'selector': 'div.promo', 'label': 'div'});
      expect(s().picked!.selector, 'div.promo');
      b().hidePicked();
      expect(s().picking, isFalse);
      expect(s().hiding, {
        'news.com': ['div.promo'],
      });
      b().unhide('news.com', 'div.promo');
      expect(s().hiding, isEmpty);
    });

    test('a site can be left unblocked and blocked again', () async {
      await b().start();
      b().toggleSite('https://shop.example.com/x');
      expect(s().allowedSites, ['shop.example.com']);
      expect(s().siteAllowed('https://shop.example.com/y'), isTrue);
      b().toggleSite('https://shop.example.com/x');
      expect(s().allowedSites, isEmpty);
    });

    test('a new link for a download waits on the browser until one is taken', () async {
      await b().start();
      final shows = <void>[];
      final sub = b().shows.listen(shows.add);
      await b().relink(id: 'd1', name: 'big.iso', page: 'https://mirror.org/get');
      await Future<void>.delayed(Duration.zero);
      expect(downloads.waits, ['d1']);
      expect(shows, hasLength(1));
      expect(s().tab!.url, 'https://mirror.org/get');
      b().relinked('d1', error: 'Expected a file download, not a stream');
      expect(s().relinking!.error, isNotNull);
      b().relinked('d1');
      expect(s().relinking, isNull);
      b().stopRelinking();
      expect(downloads.waits, ['d1']);
      await sub.cancel();
    });

    test('a password offer is answered once', () async {
      await b().start();
      await event({
        'type': 'password',
        'tab': s().current,
        'offer': 'o1',
        'origin': 'https://site.com',
        'user': 'me',
        'kind': 'new',
      });
      expect(s().offer!.user, 'me');
      b().answerOffer('save');
      expect(s().offer, isNull);
      final answer = calls.lastWhere((c) => c.method == 'passwordAnswer').arguments as Map;
      expect(answer, {'offer': 'o1', 'action': 'save'});
    });

    test('closing the last tab opens a new one', () async {
      await b().start();
      await b().closeTab(s().current!);
      expect(s().tabs, hasLength(1));
      expect(s().tab, isNotNull);
    });
  });

  group('Wi-Fi only', () {
    DownloadItem item(DownloadStatus st, {bool held = false, bool scheduled = false}) =>
        DownloadItem(
          id: '1',
          name: 'a',
          host: 'h',
          fileType: FileType.unknown,
          totalBytes: 10,
          downloadedBytes: 0,
          speedBps: 0,
          peakBps: 0,
          status: st,
          connections: 1,
          segments: const [],
          speedHistory: const [],
          addedAt: DateTime(2026),
          networkHeld: held,
          scheduled: scheduled,
        );

    test('a held download waits for Wi-Fi, not for off-peak hours', () {
      final it = item(DownloadStatus.queued, held: true, scheduled: true);
      expect(it.waitingForWifi, isTrue);
      expect(it.waitingForOffPeak, isFalse);
      expect(item(DownloadStatus.paused, held: true).waitingForWifi, isFalse);
    });

    test('the notification says so', () {
      final s = ProgressSummary.of([item(DownloadStatus.queued, held: true)]);
      expect(s.active, 1);
      expect(s.detail, 'Waiting for Wi-Fi');
      expect(ProgressSummary.of([item(DownloadStatus.queued)]).detail, 'Waiting to start');
    });
  });

  group('picked folders', () {
    const moved = PickedFolder(
      path: '/storage/emulated/0/Android/data/app/files/staging/ab12',
      tree: 'content://tree/primary%3AMovies',
      label: '/storage/emulated/0/Movies',
    );

    test('one Android lets the app write to is used as is', () {
      const direct = PickedFolder(path: '/storage/emulated/0/Download/Mine');
      expect(direct.direct, isTrue);
      expect(direct.moveTo, isNull);
      expect(moved.direct, isFalse);
      expect(moved.moveTo, 'content://tree/primary%3AMovies');
    });

    test('a staging folder shows as the folder it stands for', () {
      expect(shownFolder(moved.path, moved), '/storage/emulated/0/Movies');
      expect(shownFolder('${moved.path}/Videos', moved), '/storage/emulated/0/Movies/Videos');
      expect(shownFolder('/x', const PickedFolder(path: '/y')), '/x');
    });
  });
}
