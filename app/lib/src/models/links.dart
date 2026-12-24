import 'dart:math' as math;

/// Whether [text] is a single `http(s)` link and nothing else: what a copied link
/// looks like, as opposed to copied prose that happens to contain one.
bool isLink(String text) =>
    (text.startsWith('http://') || text.startsWith('https://')) && !text.contains(_space);

/// The first `http(s)` link in [text], or null. Apps share a link inside other
/// words ("Title — https://…"), and prose ends it with a full stop or wraps it in
/// brackets, so trailing punctuation is left off; a closing bracket the link
/// itself opened stays.
String? findLink(String text) {
  final match = _link.firstMatch(text);
  if (match == null) return null;
  final link = _trimEnd(match[0]!);
  return link.length > link.indexOf('//') + 2 ? link : null;
}

/// Most links one batch adds; the engine stops at the same (`MAX_BATCH`).
const maxBatch = 1000;

/// The links in some text, for adding several at once.
class LinkScan {
  const LinkScan(this.links, {this.repeats = 0, this.capped = false});

  static const empty = LinkScan([]);

  /// Each link once, in the order found, with patterns expanded; at most
  /// [maxBatch].
  final List<String> links;

  /// Links that came up again and are left out.
  final int repeats;

  /// There were more than [maxBatch]; the rest are left out.
  final bool capped;
}

/// Every link in [text] as written, with patterns not yet expanded: one per
/// line, inside prose, or in a web page's source.
List<String> linkTokens(String text) => [for (final m in _anyLink.allMatches(text)) ?_tidy(m[0]!)];

/// The links in [text], each once, with every pattern expanded (see
/// [expandPattern]).
LinkScan scanLinks(String text) {
  final seen = <String>{};
  final links = <String>[];
  var repeats = 0;
  for (final token in linkTokens(text)) {
    for (final link in expandPattern(token)) {
      if (!seen.add(link)) {
        repeats++;
      } else if (links.length == maxBatch) {
        return LinkScan(links, repeats: repeats, capped: true);
      } else {
        links.add(link);
      }
    }
  }
  return LinkScan(links, repeats: repeats);
}

/// One link for each value of every range in [link]: `[1-20]`, `[01-20]` (as
/// wide as written, with zeros), `[a-z]` or `[A-Z]`, counting down when the
/// first is larger. The leftmost range changes slowest. Lazy, so a huge range
/// costs only what is taken from it.
Iterable<String> expandPattern(String link) sync* {
  final ranges = _range.allMatches(link).toList();
  if (ranges.isEmpty) {
    yield link;
    return;
  }
  final literals = <String>[];
  final spans = <_Span>[];
  var at = 0;
  for (final m in ranges) {
    literals.add(link.substring(at, m.start));
    spans.add(_Span.of(m));
    at = m.end;
  }
  literals.add(link.substring(at));
  final index = List.filled(spans.length, 0);
  while (true) {
    final out = StringBuffer(literals[0]);
    for (var i = 0; i < spans.length; i++) {
      out
        ..write(spans[i].at(index[i]))
        ..write(literals[i + 1]);
    }
    yield out.toString();
    var i = spans.length - 1;
    while (i >= 0 && ++index[i] == spans[i].count) {
      index[i] = 0;
      i--;
    }
    if (i < 0) return;
  }
}

/// Whether [link] has a range [expandPattern] would expand.
bool hasPattern(String link) => _range.hasMatch(link);

/// The name a link's file gets before its server says otherwise: the last part
/// of its path, or "download". A stream is saved as `.mp4`.
String linkFileName(String link) {
  final path = link.split(_queryOrFragment).first;
  var name = path.substring(path.indexOf('//') + 2).split('/').skip(1).lastOrNull ?? '';
  try {
    name = Uri.decodeComponent(name);
  } on ArgumentError {
    /* a stray % stays as written */
  }
  if (name.isEmpty) return 'download';
  if (isStreamLink(link)) {
    final stem = name.substring(0, math.max(0, name.length - 5));
    return '${stem.isEmpty ? 'stream' : stem}.mp4';
  }
  return name;
}

/// The site a link points at.
String linkHost(String link) {
  final parts = link.split('/');
  return parts.length > 2 ? parts[2] : '';
}

/// Whether [link] is an HLS playlist (`.m3u8`), downloaded as a stream.
bool isStreamLink(String link) =>
    link.split(_queryOrFragment).first.toLowerCase().endsWith('.m3u8');

/// A range in a link: its first value, how many there are, and which way they
/// count.
class _Span {
  const _Span(this.first, this.count, this.step, this.width, this.letters);

  factory _Span.of(RegExpMatch m) {
    if (m[1] case final from?) {
      final to = m[2]!;
      final (a, b) = (int.parse(from), int.parse(to));
      bool zeros(String s) => s.length > 1 && s.startsWith('0');
      final width = zeros(from) || zeros(to) ? math.max(from.length, to.length) : 0;
      return _Span(a, (b - a).abs() + 1, b < a ? -1 : 1, width, false);
    }
    final a = (m[3] ?? m[5])!.codeUnitAt(0);
    final b = (m[4] ?? m[6])!.codeUnitAt(0);
    return _Span(a, (b - a).abs() + 1, b < a ? -1 : 1, 0, true);
  }

  final int first;
  final int count;
  final int step;
  final int width;
  final bool letters;

  String at(int i) {
    final v = first + step * i;
    return letters ? String.fromCharCode(v) : v.toString().padLeft(width, '0');
  }
}

/// A link found in text, made ready to use: `&amp;` from a page's source
/// undone, trailing punctuation off, and a host after the `//`.
String? _tidy(String raw) {
  final link = _trimEnd(raw.replaceAll('&amp;', '&'));
  final rest = link.substring(link.indexOf('//') + 2);
  return rest.isEmpty || rest.startsWith('/') ? null : link;
}

/// [link] without the punctuation prose puts after it; a closing bracket the
/// link itself opened stays.
String _trimEnd(String link) {
  bool stray(String close, String open) =>
      close.allMatches(link).length > open.allMatches(link).length;
  while (link.isNotEmpty) {
    final last = link[link.length - 1];
    final strayBracket = (last == ')' && stray(')', '(')) || (last == ']' && stray(']', '['));
    if (!_trailing.contains(last) && !strayBracket) break;
    link = link.substring(0, link.length - 1);
  }
  return link;
}

final _space = RegExp(r'\s');
final _link = RegExp(r'https?://\S+');
// also ends at quotes and angle brackets, as in a web page's source
final _anyLink = RegExp(r'https?://[^\s"<>`]+', caseSensitive: false);
final _range = RegExp(r'\[(?:(\d{1,9})-(\d{1,9})|([a-z])-([a-z])|([A-Z])-([A-Z]))\]');
final _queryOrFragment = RegExp('[?#]');
const _trailing = '.,;:!?\'">»”’';
