import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/browser.dart';
import '../services/browser_service.dart';
import 'downloads_provider.dart';

/// A download the browser caught, for the Add dialog: the page's own link,
/// with the cookie, page and browser it needs.
class BrowserDownload {
  const BrowserDownload({
    required this.url,
    this.name,
    this.headers = const [],
    this.stream = false,
    this.urls = const [],
  });

  final String url;

  /// Several at once, added as a batch; empty for one.
  final List<String> urls;
  final String? name;
  final List<(String, String)> headers;

  /// An HLS playlist rather than a file.
  final bool stream;
}

/// A long press on a link or an image in a page.
typedef PagePress = ({String tab, String? link, String? image});

/// A site's own login box: whose it is, whether what's typed goes encrypted,
/// and whether the last try was refused.
typedef AuthAsk = ({String tab, String asked, String host, bool secure, bool again});

/// Asking whether to save a sign-in the page just sent.
typedef PasswordOffer = ({String tab, String offer, String origin, String user, bool update});

/// The browser's state: its settings and saved pages, the tabs, and what the
/// current page is asking about.
class BrowserState {
  const BrowserState({
    this.started = false,
    this.tabs = const [],
    this.current,
    this.blocking = true,
    this.popups = true,
    this.lists = FilterList.defaults,
    this.userRules = '',
    this.allowedSites = const [],
    this.hiding = const {},
    this.savePasswords = true,
    this.dnsMode = DnsMode.off,
    this.dnsProvider = DnsProvider.cloudflare,
    this.dnsCustom = '',
    this.search = SearchEngine.duckduckgo,
    this.scripts = const [],
    this.bookmarks = const [],
    this.history = const [],
    this.ruleCount = 0,
    this.updatingLists = false,
    this.privateProfiles = true,
    this.offer,
    this.popup,
    this.picking = false,
    this.picked,
    this.finding = false,
    this.found,
    this.relinking,
  });

  final bool started;
  final List<BrowserTab> tabs;
  final String? current;

  /// Ad and tracker blocking.
  final bool blocking;

  /// Block pop-ups a page opens on its own.
  final bool popups;
  final List<FilterList> lists;

  /// Rules of the user's own, in the filter list format.
  final String userRules;

  /// Sites nothing is blocked on.
  final List<String> allowedSites;

  /// Elements hidden by hand: site → selectors.
  final Map<String, List<String>> hiding;
  final bool savePasswords;
  final DnsMode dnsMode;
  final DnsProvider dnsProvider;

  /// The server for [DnsProvider.custom]: an `https://` address for DNS over
  /// HTTPS, a host name for DNS over TLS.
  final String dnsCustom;
  final SearchEngine search;
  final List<UserScript> scripts;
  final List<Bookmark> bookmarks;

  /// Newest first.
  final List<Visit> history;
  final int ruleCount;
  final bool updatingLists;

  /// Private tabs keep their own cookies and storage (a recent WebView).
  final bool privateProfiles;

  final PasswordOffer? offer;

  /// A pop-up that was blocked, to open anyway.
  final ({String tab, String url})? popup;

  /// Choosing an element to hide, and the one marked so far.
  final bool picking;
  final ({String selector, String label})? picked;

  /// Finding on the page, and where the find has got.
  final bool finding;
  final ({int at, int count})? found;

  /// A download waiting for a new link from the browser, and why the last
  /// one caught was refused.
  final ({String id, String name, String? error})? relinking;

  BrowserTab? get tab => tabs.where((t) => t.id == current).firstOrNull;

  /// The tab the current one was opened from, while it's still open.
  BrowserTab? get opener {
    final from = tab?.opener;
    return from == null ? null : tabs.where((t) => t.id == from).firstOrNull;
  }

  /// Whether back has somewhere to go: in the page, out of one that was
  /// refused, or to the tab this one was opened from.
  bool get canGoBack =>
      (tab?.back ?? false) || tab?.failed?.kind == 'certificate' || opener != null;

  String get dnsServer => switch (dnsMode) {
    DnsMode.off => '',
    DnsMode.doh => dnsProvider == DnsProvider.custom ? dnsCustom : dnsProvider.doh,
    DnsMode.dot => dnsProvider == DnsProvider.custom ? dnsCustom : dnsProvider.dot,
  };

  bool isBookmarked(String url) => bookmarks.any((b) => b.url == url);

  bool siteAllowed(String url) {
    final h = Uri.tryParse(url)?.host ?? '';
    return allowedSites.any((s) => h == s || h.endsWith('.$s'));
  }

  BrowserState copyWith({
    bool? started,
    List<BrowserTab>? tabs,
    String? current,
    bool? blocking,
    bool? popups,
    List<FilterList>? lists,
    String? userRules,
    List<String>? allowedSites,
    Map<String, List<String>>? hiding,
    bool? savePasswords,
    DnsMode? dnsMode,
    DnsProvider? dnsProvider,
    String? dnsCustom,
    SearchEngine? search,
    List<UserScript>? scripts,
    List<Bookmark>? bookmarks,
    List<Visit>? history,
    int? ruleCount,
    bool? updatingLists,
    bool? privateProfiles,
    PasswordOffer? offer,
    bool clearOffer = false,
    ({String tab, String url})? popup,
    bool clearPopup = false,
    bool? picking,
    ({String selector, String label})? picked,
    bool clearPicked = false,
    bool? finding,
    ({int at, int count})? found,
    bool clearFound = false,
    ({String id, String name, String? error})? relinking,
    bool clearRelinking = false,
  }) => BrowserState(
    started: started ?? this.started,
    tabs: tabs ?? this.tabs,
    current: current ?? this.current,
    blocking: blocking ?? this.blocking,
    popups: popups ?? this.popups,
    lists: lists ?? this.lists,
    userRules: userRules ?? this.userRules,
    allowedSites: allowedSites ?? this.allowedSites,
    hiding: hiding ?? this.hiding,
    savePasswords: savePasswords ?? this.savePasswords,
    dnsMode: dnsMode ?? this.dnsMode,
    dnsProvider: dnsProvider ?? this.dnsProvider,
    dnsCustom: dnsCustom ?? this.dnsCustom,
    search: search ?? this.search,
    scripts: scripts ?? this.scripts,
    bookmarks: bookmarks ?? this.bookmarks,
    history: history ?? this.history,
    ruleCount: ruleCount ?? this.ruleCount,
    updatingLists: updatingLists ?? this.updatingLists,
    privateProfiles: privateProfiles ?? this.privateProfiles,
    offer: clearOffer ? null : offer ?? this.offer,
    popup: clearPopup ? null : popup ?? this.popup,
    picking: picking ?? this.picking,
    picked: clearPicked ? null : picked ?? this.picked,
    finding: finding ?? this.finding,
    found: clearFound ? null : found ?? this.found,
    relinking: clearRelinking ? null : relinking ?? this.relinking,
  );
}

/// Most history kept.
const maxHistory = 2000;

/// Drives the built-in browser (Android). Nothing starts until [start], the
/// first time the browser is shown.
class BrowserNotifier extends Notifier<BrowserState> {
  BrowserNotifier([this._store = const BrowserStore()]);

  final BrowserStore _store;
  StreamSubscription<Map<String, Object?>>? _sub;
  Timer? _saveSoon, _historySoon;
  int _nextId = 0;

  final _downloads = StreamController<BrowserDownload>.broadcast();
  final _presses = StreamController<PagePress>.broadcast();
  final _shows = StreamController<void>.broadcast();
  final _viewerAt = StreamController<int>.broadcast();
  final _asks = StreamController<AuthAsk>.broadcast();

  /// Login boxes sites put up, to answer with [answerAuth].
  Stream<AuthAsk> get asks => _asks.stream;

  /// Which item the gallery has on screen, as it's swiped.
  Stream<int> get viewerAt => _viewerAt.stream;
  Future<void>? _starting;

  /// Asks for the browser to be shown.
  Stream<void> get shows => _shows.stream;

  /// Downloads the browser caught, for the Add dialog.
  Stream<BrowserDownload> get downloads => _downloads.stream;

  /// Long presses on links and images.
  Stream<PagePress> get presses => _presses.stream;

  @override
  BrowserState build() {
    ref.onDispose(() {
      _sub?.cancel();
      _saveSoon?.cancel();
      _historySoon?.cancel();
    });
    return const BrowserState();
  }

  /// Loads what was saved, hands the settings to the browser, and opens the
  /// tabs left open last time (or a new one).
  Future<void> start() => _starting ??= _start();

  Future<void> _start() async {
    // called while the browser's screen is being built, when nothing may change
    await null;
    state = state.copyWith(started: true);
    _sub = BrowserChannel.events.listen(_onEvent);
    final m = await _store.load();
    final history = await _store.loadHistory();
    final caps = await BrowserChannel.call<Map<Object?, Object?>>('capabilities') ?? const {};
    state = _fromJson(
      m,
      history,
    ).copyWith(started: true, privateProfiles: caps['privateProfiles'] != false);
    await _push();
    unawaited(_loadLists(m));
    final saved = [for (final t in (m['tabs'] as List? ?? const [])) t as Map<String, dynamic>];
    if (saved.isEmpty) {
      await newTab();
    } else {
      // only the one on show loads; the rest wait until they're looked at
      final tabs = [
        for (final t in saved)
          BrowserTab(
            id: _newId(),
            url: t['url'] as String? ?? '',
            title: t['title'] as String? ?? '',
            desktop: t['desktop'] == true,
            asleep: true,
          ),
      ];
      final at = (m['current'] as int? ?? 0).clamp(0, tabs.length - 1);
      state = state.copyWith(tabs: tabs, current: tabs[at].id);
      await _wake();
    }
  }

  String _newId() => 't${DateTime.now().microsecondsSinceEpoch}-${_nextId++}';

  final _waking = <String>{};

  /// Loads the current tab's page, if it hasn't been since the app started.
  Future<void> _wake() async {
    final t = state.tab;
    if (t == null || !t.asleep || !_waking.add(t.id)) return;
    await BrowserChannel.call('open', {
      'id': t.id,
      'incognito': t.incognito,
      'desktop': t.desktop,
      'url': t.url,
    });
    _waking.remove(t.id);
    _patch(t.id, (t) => t.copyWith(asleep: false, progress: t.url.isEmpty ? 100 : 0));
  }

  BrowserState _fromJson(Map<String, dynamic> m, List<Visit> history) {
    final s = m['settings'] as Map<String, dynamic>? ?? const {};
    // lists Shinsoku added since keep their defaults
    final saved = {
      for (final l in (s['lists'] as List? ?? const []))
        (l as Map<String, dynamic>)['id'] as String: FilterList.fromJson(l),
    };
    final lists = [
      for (final d in FilterList.defaults)
        if (saved[d.id] case final l?)
          FilterList(
            id: d.id,
            name: d.name,
            url: d.url,
            builtIn: true,
            on: l.on,
            fetched: l.fetched,
            error: l.error,
          )
        else
          d,
      ...saved.values.where((l) => !l.builtIn),
    ];
    return BrowserState(
      blocking: s['blocking'] as bool? ?? true,
      popups: s['popups'] as bool? ?? true,
      lists: lists,
      userRules: s['userRules'] as String? ?? '',
      allowedSites: [...(s['allowedSites'] as List? ?? const []).cast<String>()],
      hiding: {
        for (final e in (s['hiding'] as Map<String, dynamic>? ?? const {}).entries)
          e.key: [...(e.value as List).cast<String>()],
      },
      savePasswords: s['savePasswords'] as bool? ?? true,
      dnsMode: DnsMode.values.asNameMap()[s['dnsMode']] ?? DnsMode.off,
      dnsProvider: DnsProvider.values.asNameMap()[s['dnsProvider']] ?? DnsProvider.cloudflare,
      dnsCustom: s['dnsCustom'] as String? ?? '',
      search: SearchEngine.values.asNameMap()[s['search']] ?? SearchEngine.duckduckgo,
      scripts: [
        for (final u in (m['scripts'] as List? ?? const []))
          UserScript.fromJson(u as Map<String, dynamic>),
      ],
      bookmarks: [
        for (final b in (m['bookmarks'] as List? ?? const []))
          Bookmark.fromJson(b as Map<String, dynamic>),
      ],
      history: history,
    );
  }

  Map<String, dynamic> _toJson() {
    final s = state;
    final open = s.tabs.where((t) => !t.incognito).toList();
    return {
      'settings': {
        'blocking': s.blocking,
        'popups': s.popups,
        'lists': s.lists.map((l) => l.toJson()).toList(),
        'userRules': s.userRules,
        'allowedSites': s.allowedSites,
        'hiding': s.hiding,
        'savePasswords': s.savePasswords,
        'dnsMode': s.dnsMode.name,
        'dnsProvider': s.dnsProvider.name,
        'dnsCustom': s.dnsCustom,
        'search': s.search.name,
      },
      'scripts': s.scripts.map((u) => u.toJson()).toList(),
      'bookmarks': s.bookmarks.map((b) => b.toJson()).toList(),
      // private tabs aren't kept
      'tabs': [
        for (final t in open) {'url': t.url, 'title': t.title, 'desktop': t.desktop},
      ],
      'current': open.indexWhere((t) => t.id == s.current).clamp(0, open.length),
    };
  }

  void _save() {
    _saveSoon?.cancel();
    _saveSoon = Timer(const Duration(milliseconds: 600), () => _store.save(_toJson()));
  }

  /// Settings, as the browser applies them.
  Future<void> _push() => BrowserChannel.call('settings', {
    'blocking': state.blocking,
    'popups': state.popups,
    'savePasswords': state.savePasswords,
    'allowedSites': state.allowedSites,
    'hiding': state.hiding,
    'dns': {'mode': state.dnsMode.name, 'server': state.dnsServer},
    'scripts': [
      for (final u in state.scripts)
        if (u.on)
          {
            'id': u.id,
            'name': u.meta.name,
            'code': u.code,
            'pattern': u.meta.pattern,
            'runAt': u.meta.runAt,
          },
    ],
  });

  void _set(BrowserState next) {
    state = next;
    _push();
    _save();
  }

  // ── a new link for a download ────────────────────────────────────────────

  /// Opens the page download [id] came from (or a new tab) and sends the
  /// next download caught in the browser to it, as a new link for the file.
  Future<void> relink({required String id, required String name, String? page}) async {
    await start();
    ref.read(downloadsProvider.notifier).awaitLink(id);
    state = state.copyWith(relinking: (id: id, name: name, error: null));
    await newTab(url: page != null && page.startsWith('http') ? page : '');
    _shows.add(null);
  }

  /// The waiting download took a caught link ([id]), or refused it ([error]).
  void relinked(String id, {String? error}) {
    final r = state.relinking;
    if (r == null || r.id != id) return;
    state = error == null
        ? state.copyWith(clearRelinking: true)
        : state.copyWith(relinking: (id: r.id, name: r.name, error: error));
  }

  void stopRelinking() {
    if (state.relinking == null) return;
    ref.read(downloadsProvider.notifier).awaitLink(null);
    state = state.copyWith(clearRelinking: true);
  }

  // ── filter lists ─────────────────────────────────────────────────────────

  List<Map<String, String>> get _onLists => [
    for (final l in state.lists)
      if (l.on) {'id': l.id, 'url': l.url},
  ];

  /// The lists already fetched at once; fetching any that are missing or old
  /// after.
  Future<void> _loadLists(Map<String, dynamic> m) async {
    if (!state.blocking) return;
    final n = await BrowserChannel.call<int>('loadFilters', {
      'ids': [for (final l in _onLists) l['id']],
      'user': state.userRules,
    });
    state = state.copyWith(ruleCount: n ?? 0);
    await updateLists();
  }

  /// Fetches lists that are missing or more than four days old, or all of
  /// them when [force]d, and starts using them.
  Future<void> updateLists({bool force = false}) async {
    if (state.updatingLists) return;
    state = state.copyWith(updatingLists: true);
    final status = await BrowserChannel.call<Map<Object?, Object?>>('filters', {
      'lists': _onLists,
      'user': state.userRules,
      'force': force,
    });
    final lists = [
      for (final l in state.lists)
        if (status?[l.id] case final Map<Object?, Object?> st)
          l.copyWith(
            fetched: (st['fetched'] as int?) ?? l.fetched,
            error: st['error'] as String?,
            clearError: st['error'] == null,
          )
        else
          l,
    ];
    state = state.copyWith(
      updatingLists: false,
      lists: lists,
      ruleCount: status?['rules'] as int? ?? state.ruleCount,
    );
    _save();
  }

  void setBlocking(bool on) {
    _set(state.copyWith(blocking: on));
    if (on) unawaited(updateLists());
  }

  void setPopups(bool on) => _set(state.copyWith(popups: on));

  void setList(String id, bool on) {
    _set(state.copyWith(lists: [for (final l in state.lists) l.id == id ? l.copyWith(on: on) : l]));
    unawaited(updateLists());
  }

  void addList(String name, String url, {bool on = true}) {
    final id = 'own-${DateTime.now().millisecondsSinceEpoch}';
    _set(
      state.copyWith(
        lists: [
          ...state.lists,
          FilterList(id: id, name: name, url: url, on: on),
        ],
      ),
    );
    unawaited(updateLists());
  }

  void removeList(String id) {
    _set(state.copyWith(lists: state.lists.where((l) => l.id != id).toList()));
    unawaited(updateLists());
  }

  void setUserRules(String rules) {
    _set(state.copyWith(userRules: rules));
    unawaited(updateLists());
  }

  /// Nothing blocked on the current page's site, or blocking again.
  void toggleSite(String url) {
    final host = hostOf(url);
    if (host.isEmpty) return;
    final full = Uri.tryParse(url)?.host ?? '';
    bool covers(String site) => full == site || full.endsWith('.$site');
    final sites = state.siteAllowed(url)
        ? state.allowedSites.where((site) => !covers(site)).toList()
        : [...state.allowedSites, host];
    _set(state.copyWith(allowedSites: sites));
    reload();
  }

  void removeAllowedSite(String site) =>
      _set(state.copyWith(allowedSites: state.allowedSites.where((s) => s != site).toList()));

  // ── tabs ─────────────────────────────────────────────────────────────────

  Future<void> newTab({
    String url = '',
    bool incognito = false,
    bool desktop = false,
    String? opener,
  }) async {
    final id = _newId();
    await BrowserChannel.call('open', {
      'id': id,
      'incognito': incognito,
      'desktop': desktop,
      'url': url,
    });
    state = state.copyWith(
      tabs: [
        ...state.tabs,
        BrowserTab(
          id: id,
          incognito: incognito,
          url: url,
          desktop: desktop,
          progress: url.isEmpty ? 100 : 0,
          opener: opener,
        ),
      ],
    );
    _show(id);
  }

  /// Puts tab [id] in front, without what the last one was asking about.
  void _show(String id) {
    _stopPicking();
    state = state.copyWith(
      current: id,
      clearOffer: true,
      clearPopup: true,
      clearFound: true,
      finding: false,
    );
    _save();
    unawaited(_wake());
  }

  void select(String id) {
    if (id != state.current) _show(id);
  }

  Future<void> closeTab(String id) async {
    final from = id == state.current ? state.opener?.id : null;
    await BrowserChannel.call('close', {'id': id});
    final i = state.tabs.indexWhere((t) => t.id == id);
    if (i < 0) return;
    final rest = state.tabs.where((t) => t.id != id).toList();
    if (rest.isEmpty) {
      state = state.copyWith(tabs: rest, current: '');
      await newTab();
      return;
    }
    final current = state.current;
    state = state.copyWith(tabs: rest);
    if (current == id) {
      _show(from ?? rest[(i - 1).clamp(0, rest.length - 1)].id);
    } else {
      _save();
    }
  }

  /// Closes every tab, or the private ones, and returns those that [reopen]
  /// can bring back; private tabs leave nothing to bring back.
  Future<List<BrowserTab>> closeAll({bool privateOnly = false}) async {
    final closed = [
      if (!privateOnly)
        for (final t in state.tabs)
          if (!t.incognito && t.url.isNotEmpty) t,
    ];
    for (final t in [...state.tabs]) {
      if (privateOnly && !t.incognito) continue;
      await BrowserChannel.call('close', {'id': t.id});
    }
    state = state.copyWith(
      tabs: privateOnly ? state.tabs.where((t) => !t.incognito).toList() : const [],
      current: '',
    );
    if (state.tabs.isEmpty) {
      await newTab();
    } else {
      _show(state.tabs.last.id);
    }
    return closed;
  }

  /// Opens [closed] again, as [closeAll] left them.
  void reopen(List<BrowserTab> closed) {
    if (closed.isEmpty) return;
    final back = [
      for (final t in closed)
        BrowserTab(id: _newId(), url: t.url, title: t.title, desktop: t.desktop, asleep: true),
    ];
    // the empty tab opened in their place goes
    final blank = state.tabs.where((t) => t.url.isEmpty).toList();
    for (final t in blank) {
      BrowserChannel.call('close', {'id': t.id});
    }
    state = state.copyWith(tabs: [...state.tabs.where((t) => t.url.isNotEmpty), ...back]);
    _show(back.last.id);
  }

  String? get _id => state.current;

  /// Goes to what was typed: an address, or a search for it.
  void go(String input) {
    final url = addressFor(input, state.search);
    if (url.isEmpty || _id == null) return;
    open(url);
  }

  void open(String url) {
    final id = _id;
    if (id == null) return;
    _patch(id, (t) => t.copyWith(url: url, progress: 0, clearFailed: true));
    _leftPage(id);
    BrowserChannel.call('load', {'id': id, 'url': url});
  }

  /// Back in the page, out of one that was refused, or to the tab this one was
  /// opened from, closing it. False when there is nowhere to go.
  bool back() {
    final t = state.tab;
    if (t == null || !state.canGoBack) return false;
    if (t.failed?.kind == 'certificate') {
      _leaveRefused(t.id);
    } else if (t.back) {
      _patch(t.id, (t) => t.copyWith(clearFailed: true));
      BrowserChannel.call('back', {'id': t.id});
    } else {
      closeTab(t.id);
    }
    return true;
  }

  /// A refused page never opened: what was there before is still under it.
  Future<void> _leaveRefused(String id) async {
    final under = await BrowserChannel.call<String>('where', {'id': id}) ?? '';
    if (under.isEmpty && id == state.current && state.opener != null) return closeTab(id);
    _patch(id, (t) => t.copyWith(url: under, progress: 100, clearFailed: true));
  }

  void forward() => BrowserChannel.call('forward', {'id': _id});

  void reload() {
    final t = state.tab;
    if (t == null) return;
    if (t.failed case final failed?) return open(failed.url);
    BrowserChannel.call('reload', {'id': t.id});
  }

  void stop() => BrowserChannel.call('stop', {'id': _id});

  void setDesktop(bool on) => BrowserChannel.call('desktop', {'id': _id, 'on': on});

  /// The current page through a translation service, in the phone's language.
  void translate() {
    final url = state.tab?.url ?? '';
    if (!url.startsWith('http')) return;
    final lang = PlatformDispatcher.instance.locale.languageCode;
    open('https://translate.google.com/translate?sl=auto&tl=$lang&u=${Uri.encodeComponent(url)}');
  }

  // ── finding ──────────────────────────────────────────────────────────────

  void startFind() => state = state.copyWith(finding: true, clearFound: true);

  void find(String text) => BrowserChannel.call('find', {'id': _id, 'text': text});

  void findNext({bool forward = true}) =>
      BrowserChannel.call('findNext', {'id': _id, 'forward': forward});

  void stopFind() {
    BrowserChannel.call('findClear', {'id': _id});
    state = state.copyWith(finding: false, clearFound: true);
  }

  // ── hiding elements ──────────────────────────────────────────────────────

  void startPicking() {
    BrowserChannel.call('pick', {'id': _id});
    state = state.copyWith(picking: true, clearPicked: true);
  }

  void pickBigger() => BrowserChannel.call('pickUp', {'id': _id});

  void _stopPicking() {
    if (!state.picking) return;
    BrowserChannel.call('pickStop', {'id': _id});
    state = state.copyWith(picking: false, clearPicked: true);
  }

  void cancelPicking() => _stopPicking();

  /// Hides the marked element on this site from now on. Returns what it hid,
  /// for [unhide].
  ({String host, String selector})? hidePicked() {
    final picked = state.picked;
    final host = hostOf(state.tab?.url ?? '');
    _stopPicking();
    if (picked == null || host.isEmpty) return null;
    final rules = {...state.hiding};
    rules[host] = {...?rules[host], picked.selector}.toList();
    _set(state.copyWith(hiding: rules));
    return (host: host, selector: picked.selector);
  }

  void unhide(String host, String selector) {
    final rules = {...state.hiding};
    final left = [...?rules[host]]..remove(selector);
    if (left.isEmpty) {
      rules.remove(host);
    } else {
      rules[host] = left;
    }
    _set(state.copyWith(hiding: rules));
  }

  // ── sign-ins ─────────────────────────────────────────────────────────────

  /// [action]: `save`, `never` (for this site) or `dismiss`.
  void answerOffer(String action) {
    final o = state.offer;
    if (o == null) return;
    BrowserChannel.call('passwordAnswer', {'offer': o.offer, 'action': action});
    state = state.copyWith(clearOffer: true);
  }

  void fill(String user) {
    BrowserChannel.call('fill', {'id': _id, 'user': user});
    final id = _id;
    if (id != null) _patch(id, (t) => t.copyWith(clearLogins: true));
  }

  void dismissLogins() {
    final id = _id;
    if (id != null) _patch(id, (t) => t.copyWith(clearLogins: true));
  }

  void setSavePasswords(bool on) => _set(state.copyWith(savePasswords: on));

  void dismissPopup() => state = state.copyWith(clearPopup: true);

  void openPopup() {
    final p = state.popup;
    if (p == null) return;
    final incognito = state.tabs.where((t) => t.id == p.tab).firstOrNull?.incognito ?? false;
    state = state.copyWith(clearPopup: true);
    newTab(url: p.url, incognito: incognito, opener: p.tab);
  }

  /// Answers a site's login box; without a [user], it's left unanswered.
  void answerAuth(AuthAsk ask, {String? user, String password = ''}) => BrowserChannel.call(
    'authAnswer',
    {'id': ask.tab, 'asked': ask.asked, 'user': user, 'password': password},
  );

  // ── bookmarks and history ────────────────────────────────────────────────

  /// Whether the current page is a bookmark now.
  bool toggleBookmark() {
    final t = state.tab;
    if (t == null || t.url.isEmpty) return false;
    final marks = state.isBookmarked(t.url)
        ? state.bookmarks.where((b) => b.url != t.url).toList()
        : [Bookmark(url: t.url, title: t.shownTitle), ...state.bookmarks];
    state = state.copyWith(bookmarks: marks);
    _save();
    return state.isBookmarked(t.url);
  }

  /// Puts back [marks], as they were before one was removed.
  void restoreBookmarks(List<Bookmark> marks) {
    state = state.copyWith(bookmarks: marks);
    _save();
  }

  void removeBookmark(String url) {
    state = state.copyWith(bookmarks: state.bookmarks.where((b) => b.url != url).toList());
    _save();
  }

  void removeVisit(Visit v) {
    state = state.copyWith(history: state.history.where((h) => !identical(h, v)).toList());
    _saveHistory();
  }

  void _saveHistory() {
    _historySoon?.cancel();
    _historySoon = Timer(const Duration(seconds: 2), () => _store.saveHistory(state.history));
  }

  /// What's ticked goes: history kept here, cookies, site storage and the cache.
  Future<void> clearData({
    bool history = false,
    bool cookies = false,
    bool storage = false,
    bool cache = false,
  }) async {
    if (history) {
      state = state.copyWith(history: const []);
      await _store.saveHistory(const []);
    }
    await BrowserChannel.call('clear', {'cookies': cookies, 'storage': storage, 'cache': cache});
  }

  // ── DNS, search, scripts ─────────────────────────────────────────────────

  void setDns({DnsMode? mode, DnsProvider? provider, String? custom}) =>
      _set(state.copyWith(dnsMode: mode, dnsProvider: provider, dnsCustom: custom));

  /// Whether the DNS server answers: null when it does, else why not.
  Future<String?> testDns(DnsMode mode, String server) async =>
      BrowserChannel.call<String>('testDns', {'mode': mode.name, 'server': server});

  void setSearch(SearchEngine e) => _set(state.copyWith(search: e));

  void saveScript(UserScript script) {
    final exists = state.scripts.any((s) => s.id == script.id);
    _set(
      state.copyWith(
        scripts: exists
            ? [for (final s in state.scripts) s.id == script.id ? script : s]
            : [...state.scripts, script],
      ),
    );
  }

  void removeScript(String id) =>
      _set(state.copyWith(scripts: state.scripts.where((s) => s.id != id).toList()));

  // ── what the browser says ────────────────────────────────────────────────

  void _patch(String id, BrowserTab Function(BrowserTab) f) {
    final i = state.tabs.indexWhere((t) => t.id == id);
    if (i < 0) return;
    state = state.copyWith(tabs: [...state.tabs]..[i] = f(state.tabs[i]));
  }

  /// Tab [id] went to another page: what the last one asked about goes with it.
  /// An offer to save a password stays, as signing in is what left the page.
  void _leftPage(String id) {
    _patch(id, (t) => t.copyWith(clearLogins: true));
    if (id != state.current) return;
    _stopPicking();
    state = state.copyWith(clearPopup: true, clearFound: true, finding: false);
  }

  static String _page(String url) => url.split('#').first;

  void _onEvent(Map<String, Object?> e) {
    final tab = e['tab'] as String?;
    switch (e['type']) {
      case 'state':
        final url = e['url'] as String? ?? '';
        final was = state.tabs.where((t) => t.id == tab).firstOrNull;
        // a page that changes itself without loading another, once signed in
        if (was != null && _page(was.url) != _page(url)) {
          _patch(tab!, (t) => t.copyWith(clearLogins: true));
        }
        _patch(
          tab!,
          (t) => t.copyWith(
            // a new tab's start page stays until a page loads, and the address
            // of a page that couldn't be opened while the app says so
            url: url.isEmpty || url == 'about:blank' || t.failed != null ? t.url : url,
            title: t.failed != null ? '' : e['title'] as String? ?? '',
            progress: e['progress'] as int? ?? 100,
            back: e['back'] == true,
            forward: e['forward'] == true,
            blocked: e['blocked'] as int? ?? 0,
            desktop: e['desktop'] == true,
          ),
        );
        if (tab == state.current) _save();
      case 'page':
        _patch(tab!, (t) => t.copyWith(clearFailed: true));
        _leftPage(tab);
      case 'failed':
        final url = e['url'] as String;
        _patch(
          tab!,
          (t) => t.copyWith(
            url: url,
            progress: 100,
            failed: (url: url, kind: e['kind'] as String? ?? 'other'),
          ),
        );
      case 'auth':
        final AuthAsk ask = (
          tab: tab!,
          asked: e['asked'] as String,
          host: e['host'] as String? ?? '',
          secure: e['secure'] == true,
          again: e['again'] == true,
        );
        // only the page on show may ask
        tab == state.current && _asks.hasListener ? _asks.add(ask) : answerAuth(ask);
      case 'visited':
        _visited(e['url'] as String, e['title'] as String? ?? '');
      case 'media':
        _patch(
          tab!,
          (t) => t.copyWith(
            media: [
              for (final m in (e['items'] as List? ?? const []))
                SpottedMedia.fromMap(m as Map, page: t.title),
            ],
          ),
        );
      case 'viewer':
        _viewerAt.add(e['at'] as int? ?? 0);
      case 'logins':
        _patch(
          tab!,
          (t) => t.copyWith(
            logins: (
              origin: e['origin'] as String,
              users: [...(e['users'] as List).cast<String>()],
            ),
          ),
        );
      case 'password':
        if (tab != state.current) return;
        state = state.copyWith(
          offer: (
            tab: tab!,
            offer: e['offer'] as String,
            origin: e['origin'] as String,
            user: e['user'] as String? ?? '',
            update: e['kind'] == 'update',
          ),
        );
      case 'picked':
        if (state.picking && tab == state.current) {
          state = state.copyWith(
            picked: (selector: e['selector'] as String, label: e['label'] as String? ?? ''),
          );
        }
      case 'found':
        if (tab == state.current) {
          state = state.copyWith(found: (at: e['at'] as int? ?? 0, count: e['count'] as int? ?? 0));
        }
      case 'popup':
        if (tab == state.current) {
          state = state.copyWith(popup: (tab: tab!, url: e['url'] as String));
        }
      case 'newTab':
        newTab(url: e['url'] as String, incognito: e['incognito'] == true, opener: tab);
      case 'download':
        _caught(e);
      case 'press':
        _presses.add((tab: tab!, link: e['link'] as String?, image: e['image'] as String?));
      case 'crashed':
        // WebView's page process went: a fresh tab in its place
        final old = state.tabs.where((t) => t.id == tab).firstOrNull;
        if (old != null) {
          closeTab(
            old.id,
          ).then((_) => newTab(url: e['url'] as String? ?? old.url, incognito: old.incognito));
        }
    }
  }

  void _visited(String url, String title) {
    final h = state.history;
    if (h.isNotEmpty && h.first.url == url) {
      // the same page again: a newer time and maybe a better title
      state = state.copyWith(
        history: [
          Visit(url: url, title: title, at: DateTime.now()),
          ...h.skip(1),
        ],
      );
    } else {
      state = state.copyWith(
        history: [
          Visit(url: url, title: title, at: DateTime.now()),
          ...h.take(maxHistory - 1),
        ],
      );
    }
    _saveHistory();
  }

  void _caught(Map<String, Object?> e) {
    final tab = e['tab'] as String?;
    final url = e['url'] as String;
    final headers = <(String, String)>[
      if (e['cookie'] case final String cookie when cookie.isNotEmpty) ('Cookie', cookie),
      if (e['authorization'] case final String login) ('Authorization', login),
      if (e['referer'] case final String page when page.isNotEmpty) ('Referer', page),
      if (e['userAgent'] case final String ua when ua.isNotEmpty) ('User-Agent', ua),
    ];
    _downloads.add(
      BrowserDownload(
        url: url,
        name: e['name'] as String?,
        headers: headers,
        stream: (e['mime'] as String? ?? '').contains('mpegurl') || url.contains('.m3u8'),
      ),
    );
    // a tab opened just to download (target=_blank) has nothing to show
    final t = state.tabs.where((x) => x.id == tab).firstOrNull;
    if (e['blank'] == true && t != null && !t.back && state.tabs.length > 1) closeTab(t.id);
  }

  /// Stops what the gallery plays, as when the app leaves the screen.
  void pauseViewer() => BrowserChannel.call('viewerPause');

  /// A picture on the current page, fetched as the page fetched it; null when
  /// it can't be.
  Future<Uint8List?> picture(String url) =>
      BrowserChannel.call<Uint8List>('picture', {'id': _id, 'url': url});

  /// Downloads every one of [media], with the page as their referrer and the
  /// browser's name: no dialog, as a batch. One set of headers goes to all of
  /// them, so the cookie is sent only when they are all on one site.
  Future<void> downloadMany(List<SpottedMedia> media) async {
    if (media.isEmpty) return;
    final page = state.tab?.url ?? '';
    final h = await BrowserChannel.call<Map<Object?, Object?>>('requestHeaders', {
      'id': _id,
      'url': media.first.url,
    });
    final ua = h?['userAgent'] as String? ?? '';
    final cookie = h?['cookie'] as String? ?? '';
    final login = h?['authorization'] as String?;
    final site = Uri.tryParse(media.first.url)?.origin;
    final oneSite = media.every((m) => Uri.tryParse(m.url)?.origin == site);
    _downloads.add(
      BrowserDownload(
        url: media.first.url,
        urls: [for (final m in media) m.url],
        headers: [
          if (oneSite && cookie.isNotEmpty) ('Cookie', cookie),
          if (oneSite && login != null) ('Authorization', login),
          if (page.startsWith('http')) ('Referer', page),
          if (ua.isNotEmpty) ('User-Agent', ua),
        ],
      ),
    );
  }

  /// Hands [media] the page played to the Add dialog.
  Future<void> downloadMedia(SpottedMedia media) => downloadLink(media.url, stream: media.stream);

  /// A link or image to the Add dialog, with what the page would send for it:
  /// its cookie, the page, and the browser's name.
  Future<void> downloadLink(String url, {bool? stream}) async {
    final page = state.tab?.url ?? '';
    final h = await BrowserChannel.call<Map<Object?, Object?>>('requestHeaders', {
      'id': _id,
      'url': url,
    });
    final cookie = h?['cookie'] as String? ?? '';
    final ua = h?['userAgent'] as String? ?? '';
    _downloads.add(
      BrowserDownload(
        url: url,
        stream: stream ?? Uri.tryParse(url)?.path.toLowerCase().endsWith('.m3u8') ?? false,
        headers: [
          if (cookie.isNotEmpty) ('Cookie', cookie),
          if (h?['authorization'] case final String login) ('Authorization', login),
          if (page.startsWith('http')) ('Referer', page),
          if (ua.isNotEmpty) ('User-Agent', ua),
        ],
      ),
    );
  }
}

final browserProvider = NotifierProvider<BrowserNotifier, BrowserState>(BrowserNotifier.new);
