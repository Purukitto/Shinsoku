import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/models/box_commands.dart';

void main() {
  final ran = <String>[];
  final commands = [
    for (final (label, words) in [
      ('Add URL', 'new download link'),
      ('Add several links', 'batch list pattern'),
      ('Pause all', 'stop'),
      ('Resume all', 'start'),
      ('Show Completed', 'finished done'),
      ('Open Settings', 'preferences'),
    ])
      BoxCommand(label, () => ran.add(label), words: words),
  ];
  final links = <(String, int)>[];
  List<String> offer(String text) => [
    for (final c in boxSuggestions(text, commands, onLinks: (t, n) => links.add((t, n)))) c.label,
  ];

  setUp(() {
    ran.clear();
    links.clear();
  });

  test('a pasted link is offered for download, and nothing else', () {
    final offers = boxSuggestions(
      ' https://e.com/files/a%20b.zip ',
      commands,
      onLinks: (t, n) => links.add((t, n)),
    );
    expect(offers.map((o) => o.label), ['Download this link']);
    expect(offers.single.note, 'a b.zip · e.com');
    offers.single.run();
    expect(links, [('https://e.com/files/a%20b.zip', 1)]);
  });

  test('several links, or a series, are offered together', () {
    expect(offer('https://e.com/ep[1-3].mp4'), ['Download 3 files…']);
    expect(offer('https://e.com/a.zip https://e.com/b.zip'), ['Download 2 files…']);
  });

  test('each word typed begins a word of the command', () {
    expect(offer('pau'), ['Pause all']);
    expect(offer('add'), ['Add URL', 'Add several links']);
    expect(offer('add pat'), ['Add several links']);
    expect(offer('fin'), ['Show Completed']);
    expect(offer('ALL'), ['Pause all', 'Resume all']);
  });

  test('nothing for an empty box, or words no command has', () {
    expect(offer(''), isEmpty);
    expect(offer('   '), isEmpty);
    expect(offer('ubuntu iso'), isEmpty);
    // inside a word is not the start of one
    expect(offer('use'), isEmpty);
  });
}
