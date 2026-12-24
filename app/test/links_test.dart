import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/models/links.dart';

void main() {
  group('isLink', () {
    test('takes a bare link', () {
      expect(isLink('https://example.com/a.zip'), isTrue);
      expect(isLink('http://example.com'), isTrue);
    });

    test('refuses other text', () {
      expect(isLink('see https://example.com/a.zip'), isFalse);
      expect(isLink('https://example.com/a b.zip'), isFalse);
      expect(isLink('ftp://example.com/a.zip'), isFalse);
      expect(isLink(''), isFalse);
    });
  });

  group('findLink', () {
    test('finds a link inside shared text', () {
      expect(
        findLink('Ubuntu 24.04 — https://releases.ubuntu.com/24.04/ubuntu.iso'),
        'https://releases.ubuntu.com/24.04/ubuntu.iso',
      );
      expect(findLink('first http://a.example/1 then https://b.example/2'), 'http://a.example/1');
    });

    test('leaves off trailing punctuation', () {
      expect(findLink('Get it at https://example.com/a.zip.'), 'https://example.com/a.zip');
      expect(findLink('(https://example.com/a.zip)'), 'https://example.com/a.zip');
      expect(findLink('"https://example.com/a.zip",'), 'https://example.com/a.zip');
    });

    test('keeps a bracket the link opened', () {
      expect(
        findLink('https://en.wikipedia.org/wiki/Bolt_(lightning)'),
        'https://en.wikipedia.org/wiki/Bolt_(lightning)',
      );
      expect(
        findLink('(see https://en.wikipedia.org/wiki/Bolt_(lightning))'),
        'https://en.wikipedia.org/wiki/Bolt_(lightning)',
      );
    });

    test('is null without a link', () {
      expect(findLink('just some words'), isNull);
      expect(findLink('https://'), isNull);
      expect(findLink('https://.'), isNull);
    });
  });

  group('expandPattern', () {
    test('counts through a range', () {
      expect(expandPattern('https://e.com/p[1-3].jpg').toList(), [
        'https://e.com/p1.jpg',
        'https://e.com/p2.jpg',
        'https://e.com/p3.jpg',
      ]);
    });

    test('keeps zeros as wide as written', () {
      expect(expandPattern('https://e.com/[08-10].jpg').toList(), [
        'https://e.com/08.jpg',
        'https://e.com/09.jpg',
        'https://e.com/10.jpg',
      ]);
      expect(expandPattern('https://e.com/[1-100].jpg').elementAt(8), 'https://e.com/9.jpg');
      expect(expandPattern('https://e.com/[001-100].jpg').first, 'https://e.com/001.jpg');
    });

    test('counts down, and through letters', () {
      expect(expandPattern('https://e.com/[3-1]').toList(), [
        'https://e.com/3',
        'https://e.com/2',
        'https://e.com/1',
      ]);
      expect(expandPattern('https://e.com/[a-c]').join(' '), contains('https://e.com/b'));
      expect(expandPattern('https://e.com/[X-Z]').last, 'https://e.com/Z');
    });

    test('the leftmost range changes slowest', () {
      expect(expandPattern('https://e.com/s[1-2]e[1-2]').toList(), [
        'https://e.com/s1e1',
        'https://e.com/s1e2',
        'https://e.com/s2e1',
        'https://e.com/s2e2',
      ]);
    });

    test('leaves other brackets as they are', () {
      for (final link in [
        'http://[::1]:8080/a.bin',
        'https://e.com/a?ids[]=1',
        'https://e.com/[a-9]',
      ]) {
        expect(expandPattern(link).toList(), [link]);
      }
    });

    test('costs only what is taken', () {
      expect(expandPattern('https://e.com/[1-999999999]/[1-999999999]').take(2).length, 2);
    });
  });

  group('scanLinks', () {
    test('finds one link per line, and links in prose', () {
      final scan = scanLinks(
        'https://e.com/a.zip\r\n'
        'http://e.com/b.zip\n'
        'Also see https://e.com/c.zip, and (https://e.com/d.zip).',
      );
      expect(scan.links, [
        'https://e.com/a.zip',
        'http://e.com/b.zip',
        'https://e.com/c.zip',
        'https://e.com/d.zip',
      ]);
      expect(scan.repeats, 0);
      expect(scan.capped, isFalse);
    });

    test("reads a web page's source", () {
      final scan = scanLinks(
        '<a href="https://e.com/a.jpg?w=1&amp;h=2">a</a>'
        "<img src='https://e.com/b.png'><a href=https://e.com/c.gif>c</a>",
      );
      expect(scan.links, [
        'https://e.com/a.jpg?w=1&h=2',
        'https://e.com/b.png',
        'https://e.com/c.gif',
      ]);
    });

    test('expands patterns and leaves out repeats', () {
      final scan = scanLinks(
        'https://e.com/[1-3].jpg\nhttps://e.com/2.jpg\nhttps://e.com/[1-3].jpg',
      );
      expect(scan.links, ['https://e.com/1.jpg', 'https://e.com/2.jpg', 'https://e.com/3.jpg']);
      expect(scan.repeats, 4);
    });

    test('a pattern at the end keeps its bracket', () {
      expect(scanLinks('[https://e.com/p[1-2]]').links, ['https://e.com/p1', 'https://e.com/p2']);
    });

    test('stops at the most one batch takes', () {
      final scan = scanLinks('https://e.com/[1-5000].jpg');
      expect(scan.links.length, maxBatch);
      expect(scan.links.last, 'https://e.com/$maxBatch.jpg');
      expect(scan.capped, isTrue);
    });

    test('needs a host', () {
      expect(scanLinks('https:// http:///path plain words').links, isEmpty);
    });
  });

  group('link names', () {
    test('take the last part of the path', () {
      expect(linkFileName('https://e.com/files/My%20file.zip?x=1#top'), 'My file.zip');
      expect(linkFileName('https://e.com/dir/'), 'download');
      expect(linkFileName('https://e.com'), 'download');
      expect(linkFileName('https://e.com/%zz.bin'), '%zz.bin');
    });

    test('a stream is saved as .mp4', () {
      expect(isStreamLink('https://e.com/v/index.M3U8?token=1'), isTrue);
      expect(linkFileName('https://e.com/v/index.m3u8?token=1'), 'index.mp4');
      expect(isStreamLink('https://e.com/v/index.m3u'), isFalse);
    });

    test('host', () {
      expect(linkHost('https://cdn.e.com:8443/a.bin'), 'cdn.e.com:8443');
    });
  });
}
