import 'links.dart';

/// Something the search box can run: a command, or the download of what was
/// pasted into it.
class BoxCommand {
  const BoxCommand(this.label, this.run, {this.words = '', this.note = ''});

  final String label;

  /// More words it answers to, beyond its label.
  final String words;

  /// Said beside it, in grey.
  final String note;
  final void Function() run;
}

/// What the search box offers for [text]: with links in it, their download
/// first ([onLinks] gets the text); then each of [commands] that every word
/// typed begins a word of. Nothing for an empty box.
List<BoxCommand> boxSuggestions(
  String text,
  List<BoxCommand> commands, {
  required void Function(String text, int count) onLinks,
}) {
  final query = text.trim();
  if (query.isEmpty) return const [];
  final scan = linkTokens(query).isEmpty ? LinkScan.empty : scanLinks(query);
  if (scan.links.isNotEmpty) {
    final n = scan.links.length;
    final first = scan.links.first;
    return [
      BoxCommand(
        n == 1 ? 'Download this link' : 'Download $n files…',
        () => onLinks(query, n),
        note: n == 1
            ? '${linkFileName(first)} · ${linkHost(first)}'
            : '${linkFileName(first)} … ${linkFileName(scan.links.last)}',
      ),
    ];
  }
  final typed = query.toLowerCase().split(RegExp(r'\s+'));
  return [
    for (final c in commands)
      if (_answers(c, typed)) c,
  ].take(5).toList();
}

bool _answers(BoxCommand c, List<String> typed) {
  final words = '${c.label} ${c.words}'.toLowerCase().split(' ');
  return typed.every((t) => words.any((w) => w.startsWith(t)));
}
