/// The built-in browser's data: what Dart keeps (settings, bookmarks,
/// history, userscripts) and what it is told about each tab.
library;

/// A search engine for what's typed in the address bar that isn't an address.
enum SearchEngine {
  duckduckgo('DuckDuckGo', 'https://duckduckgo.com/?q='),
  google('Google', 'https://www.google.com/search?q='),
  bing('Bing', 'https://www.bing.com/search?q='),
  brave('Brave Search', 'https://search.brave.com/search?q='),
  startpage('Startpage', 'https://www.startpage.com/do/search?q=');

  const SearchEngine(this.label, this.prefix);
  final String label;
  final String prefix;
}

/// What the address bar does with [text]: the address it names, or a search.
String addressFor(String text, SearchEngine engine) {
  final t = text.trim();
  if (t.isEmpty) return '';
  final lower = t.toLowerCase();
  if (RegExp(r'^(https?|about|data|file):', caseSensitive: false).hasMatch(t)) return t;
  if (!t.contains(RegExp(r'\s'))) {
    if (RegExp(r'^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?(/.*)?$').hasMatch(lower)) {
      return 'http://$t';
    }
    if (RegExp(r'^[\w-]+(\.[\w-]+)*\.[a-z][a-z0-9-]{1,}(:\d+)?([/?#].*)?$').hasMatch(lower)) {
      return 'https://$t';
    }
  }
  return '${engine.prefix}${Uri.encodeQueryComponent(t)}';
}

/// The web address [text] gives for a list or a script to fetch, `https://`
/// added when it's left out; null when it isn't one.
String? fetchAddress(String text) {
  final t = text.trim();
  if (t.contains(RegExp(r'\s'))) return null;
  final url = RegExp(r'^https?://', caseSensitive: false).hasMatch(t) ? t : 'https://$t';
  final host = Uri.tryParse(url)?.host ?? '';
  return host == 'localhost' || host.contains('.') && !host.endsWith('.') ? url : null;
}

/// Whether Shinsoku can fetch [url] itself. A `blob:` or `data:` file exists
/// only inside the page that made it.
bool canFetch(String url) => RegExp(r'^https?://', caseSensitive: false).hasMatch(url);

/// The host of [url] without `www.`, for showing.
String hostOf(String url) {
  final h = Uri.tryParse(url)?.host ?? '';
  return h.startsWith('www.') ? h.substring(4) : h;
}

/// As much of [host] as [fits], its front parts left out first: the end of a
/// name is what says whose site it is.
String shownHost(String host, bool Function(String text) fits) {
  if (fits(host)) return host;
  final parts = host.split('.');
  for (var i = 1; i < parts.length - 1; i++) {
    final shorter = '…${parts.sublist(i).join('.')}';
    if (fits(shorter)) return shorter;
  }
  return parts.length > 2 ? '…${parts.sublist(parts.length - 2).join('.')}' : host;
}

/// A filter list of ad and tracker blocking rules.
class FilterList {
  const FilterList({
    required this.id,
    required this.name,
    required this.url,
    this.on = true,
    this.builtIn = false,
    this.fetched = 0,
    this.error,
  });

  final String id;
  final String name;
  final String url;
  final bool on;

  /// One Shinsoku offers, which can be turned off but not removed.
  final bool builtIn;

  /// When it was last fetched (ms since epoch); 0 for never.
  final int fetched;

  /// Why the last fetch failed.
  final String? error;

  FilterList copyWith({bool? on, int? fetched, String? error, bool clearError = false}) =>
      FilterList(
        id: id,
        name: name,
        url: url,
        on: on ?? this.on,
        builtIn: builtIn,
        fetched: fetched ?? this.fetched,
        error: clearError ? null : error ?? this.error,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    'on': on,
    'builtIn': builtIn,
    'fetched': fetched,
    if (error != null) 'error': error,
  };

  factory FilterList.fromJson(Map<String, dynamic> m) => FilterList(
    id: m['id'] as String,
    name: m['name'] as String? ?? '',
    url: m['url'] as String? ?? '',
    on: m['on'] as bool? ?? true,
    builtIn: m['builtIn'] as bool? ?? false,
    fetched: m['fetched'] as int? ?? 0,
    error: m['error'] as String?,
  );

  static const defaults = [
    FilterList(
      id: 'easylist',
      name: 'EasyList',
      url: 'https://easylist.to/easylist/easylist.txt',
      builtIn: true,
    ),
    FilterList(
      id: 'easyprivacy',
      name: 'EasyPrivacy',
      url: 'https://easylist.to/easylist/easyprivacy.txt',
      builtIn: true,
    ),
    FilterList(
      id: 'pgl',
      name: 'Peter Lowe’s ad and tracking servers',
      url:
          'https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext',
      builtIn: true,
    ),
    FilterList(
      id: 'annoyances',
      name: 'Fanboy’s annoyances (cookie notices, pop-ups)',
      url: 'https://secure.fanboy.co.nz/fanboy-annoyance.txt',
      on: false,
      builtIn: true,
    ),
  ];
}

/// A DNS server to look sites up with, over HTTPS or TLS.
enum DnsProvider {
  cloudflare('Cloudflare', 'https://cloudflare-dns.com/dns-query', 'one.one.one.one'),
  google('Google', 'https://dns.google/dns-query', 'dns.google'),
  quad9('Quad9', 'https://dns.quad9.net/dns-query', 'dns.quad9.net'),
  adguard('AdGuard', 'https://dns.adguard-dns.com/dns-query', 'dns.adguard-dns.com'),
  custom('Your own', '', '');

  const DnsProvider(this.label, this.doh, this.dot);
  final String label;
  final String doh;
  final String dot;
}

/// How the browser looks sites up.
enum DnsMode {
  off('The phone’s'),
  doh('Over HTTPS'),
  dot('Over TLS');

  const DnsMode(this.label);
  final String label;
}

/// A userscript: JavaScript that runs on the pages it names.
class UserScript {
  const UserScript({required this.id, required this.code, this.on = true, this.added = 0});

  final String id;
  final String code;
  final bool on;
  final int added;

  ScriptMeta get meta => ScriptMeta.parse(code);

  UserScript copyWith({String? code, bool? on}) =>
      UserScript(id: id, code: code ?? this.code, on: on ?? this.on, added: added);

  Map<String, dynamic> toJson() => {'id': id, 'code': code, 'on': on, 'added': added};

  factory UserScript.fromJson(Map<String, dynamic> m) => UserScript(
    id: m['id'] as String,
    code: m['code'] as String? ?? '',
    on: m['on'] as bool? ?? true,
    added: m['added'] as int? ?? 0,
  );
}

/// What a userscript's `==UserScript==` block says about it.
class ScriptMeta {
  const ScriptMeta({
    required this.name,
    this.description = '',
    this.version = '',
    this.matches = const [],
    this.includes = const [],
    this.excludes = const [],
    this.runAt = 'document-end',
  });

  final String name;
  final String description;
  final String version;
  final List<String> matches;
  final List<String> includes;
  final List<String> excludes;

  /// `document-start`, `document-end` or `document-idle`.
  final String runAt;

  static ScriptMeta parse(String code) {
    final block = RegExp(r'==UserScript==([\s\S]*?)==/UserScript==').firstMatch(code)?.group(1);
    String name = '';
    var description = '', version = '', runAt = 'document-end';
    final matches = <String>[], includes = <String>[], excludes = <String>[];
    for (final line in (block ?? '').split('\n')) {
      final m = RegExp(r'^\s*//\s*@([\w:-]+)\s+(.+?)\s*$').firstMatch(line);
      if (m == null) continue;
      final value = m.group(2)!;
      switch (m.group(1)) {
        case 'name' when name.isEmpty:
          name = value;
        case 'description' when description.isEmpty:
          description = value;
        case 'version':
          version = value;
        case 'match':
          matches.add(value);
        case 'include':
          includes.add(value);
        case 'exclude' || 'exclude-match':
          excludes.add(value);
        case 'run-at':
          if (const ['document-start', 'document-end', 'document-idle'].contains(value)) {
            runAt = value;
          }
      }
    }
    return ScriptMeta(
      name: name.isEmpty ? 'Untitled script' : name,
      description: description,
      version: version,
      matches: matches,
      includes: includes,
      excludes: excludes,
      runAt: runAt,
    );
  }

  /// One regular expression for the pages it runs on, which both JavaScript
  /// and Java read the same way.
  String get pattern {
    final on = [...matches.map(matchPattern), ...includes.map(includePattern)];
    final off = excludes.map(
      (e) => e.contains('://') && !e.startsWith('/') ? matchPattern(e) : includePattern(e),
    );
    final yes = on.isEmpty ? '.*' : on.join('|');
    final no = off.isEmpty ? '' : '(?!(?:${off.join('|')})\$)';
    return '^$no(?:$yes)\$';
  }

  /// An `@match` pattern (`*://*.example.com/*`) as a regular expression.
  static String matchPattern(String p) {
    if (p == '<all_urls>') return 'https?://.*';
    final m = RegExp(r'^(\*|https?|file|ftp)://([^/]*)(/.*)?$').firstMatch(p);
    if (m == null) return _esc(p);
    final scheme = m.group(1) == '*' ? 'https?' : m.group(1)!;
    final host = m.group(2)!;
    final hostRe = host == '*'
        ? '[^/]*'
        : host.startsWith('*.')
        ? '(?:[^/]*\\.)?${_esc(host.substring(2))}'
        : _esc(host);
    final path = (m.group(3) ?? '/').split('*').map(_esc).join('.*');
    return '$scheme://$hostRe(?::\\d+)?$path';
  }

  /// An `@include` glob, or a `/regular expression/`, as a regular expression.
  static String includePattern(String p) {
    // a regular expression finds its match anywhere in the address, as
    // script managers test it
    if (p.length > 2 && p.startsWith('/') && p.endsWith('/')) {
      return '.*(?:${p.substring(1, p.length - 1)}).*';
    }
    return p.split('*').map(_esc).join('.*');
  }

  static String _esc(String s) =>
      s.replaceAllMapped(RegExp(r'[.+?^${}()|[\]\\]'), (m) => '\\${m[0]}');
}

/// A video, audio file, stream or picture a page shows, plays or asked for.
class SpottedMedia {
  const SpottedMedia({
    required this.url,
    required this.kind,
    this.poster = '',
    this.page = '',
    this.width = 0,
    this.height = 0,
  });

  final String url;

  /// `stream` (HLS), `video`, `audio` or `image`.
  final String kind;

  /// A picture to preview a video by: its poster, or the page's own picture.
  final String poster;

  /// The title of the page it's on.
  final String page;

  /// Its size in pixels, when the page knew it; 0 when not.
  final int width;
  final int height;

  bool get stream => kind == 'stream';
  bool get image => kind == 'image';

  /// What to show for it before it plays: the picture itself, or a poster.
  String get thumb => image ? url : poster;

  /// The file's name from its address; a stream's is a playlist's, which says
  /// nothing, so it goes by the page's title.
  String get name {
    if (stream && page.isNotEmpty) return page;
    // the raw path: a page's address may carry a broken escape, which
    // pathSegments would throw on
    final path = Uri.tryParse(url)?.path ?? '';
    final seg = path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? '';
    if (seg.isEmpty) return hostOf(url);
    try {
      return Uri.decodeComponent(seg);
    } on FormatException {
      return seg;
    } on ArgumentError {
      return seg;
    }
  }

  String get kindLabel => switch (kind) {
    'stream' => 'Stream',
    'audio' => 'Audio',
    'image' => 'Picture',
    _ => 'Video',
  };

  /// "1920 × 1080", when the size is known.
  String? get size => width > 0 && height > 0 ? '$width × $height' : null;

  /// As the gallery takes it.
  Map<String, Object> toMap() => {'url': url, 'kind': kind, 'poster': poster};

  factory SpottedMedia.fromMap(Map<Object?, Object?> m, {String page = ''}) => SpottedMedia(
    page: page,
    url: m['url'] as String,
    kind: m['kind'] as String? ?? 'video',
    poster: m['poster'] as String? ?? '',
    width: (m['w'] as num?)?.toInt() ?? 0,
    height: (m['h'] as num?)?.toInt() ?? 0,
  );
}

/// A page the browser has been to.
class Visit {
  const Visit({required this.url, required this.title, required this.at});

  final String url;
  final String title;
  final DateTime at;

  Map<String, dynamic> toJson() => {'u': url, 't': title, 'at': at.millisecondsSinceEpoch};

  factory Visit.fromJson(Map<String, dynamic> m) => Visit(
    url: m['u'] as String,
    title: m['t'] as String? ?? '',
    at: DateTime.fromMillisecondsSinceEpoch(m['at'] as int? ?? 0),
  );
}

/// A saved page.
class Bookmark {
  const Bookmark({required this.url, required this.title});

  final String url;
  final String title;

  Map<String, dynamic> toJson() => {'u': url, 't': title};

  factory Bookmark.fromJson(Map<String, dynamic> m) =>
      Bookmark(url: m['u'] as String, title: m['t'] as String? ?? '');
}

/// One open tab, as the browser last told it.
class BrowserTab {
  const BrowserTab({
    required this.id,
    this.incognito = false,
    this.url = '',
    this.title = '',
    this.progress = 100,
    this.back = false,
    this.forward = false,
    this.blocked = 0,
    this.desktop = false,
    this.media = const [],
    this.logins,
    this.opener,
    this.asleep = false,
    this.failed,
  });

  final String id;
  final bool incognito;

  /// Empty for a new tab that shows the start page.
  final String url;
  final String title;
  final int progress;
  final bool back;
  final bool forward;

  /// Requests blocked on the current page.
  final int blocked;

  /// Asks for sites' desktop pages.
  final bool desktop;

  final List<SpottedMedia> media;

  /// Saved sign-ins for the page's sign-in form.
  final ({String origin, List<String> users})? logins;

  /// The tab whose link opened this one; back returns to it.
  final String? opener;

  /// Left open last time and not looked at since: its page isn't loaded yet.
  final bool asleep;

  /// The page that couldn't be opened, and why: `offline`, `host`, `connect`,
  /// `timeout`, `certificate`, `dns` or `other`.
  final ({String url, String kind})? failed;

  bool get loading => progress < 100 && url.isNotEmpty;

  String get shownTitle => title.isNotEmpty && title != url ? title : hostOf(url);

  BrowserTab copyWith({
    String? url,
    String? title,
    int? progress,
    bool? back,
    bool? forward,
    int? blocked,
    bool? desktop,
    List<SpottedMedia>? media,
    ({String origin, List<String> users})? logins,
    bool clearLogins = false,
    bool? asleep,
    ({String url, String kind})? failed,
    bool clearFailed = false,
  }) => BrowserTab(
    id: id,
    incognito: incognito,
    url: url ?? this.url,
    title: title ?? this.title,
    progress: progress ?? this.progress,
    back: back ?? this.back,
    forward: forward ?? this.forward,
    blocked: blocked ?? this.blocked,
    desktop: desktop ?? this.desktop,
    media: media ?? this.media,
    logins: clearLogins ? null : logins ?? this.logins,
    opener: opener,
    asleep: asleep ?? this.asleep,
    failed: clearFailed ? null : failed ?? this.failed,
  );
}
