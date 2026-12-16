import 'package:flutter_test/flutter_test.dart';
import 'package:shinsoku/src/services/version_service.dart';

void main() {
  test('a release is read with its files, and without a version it is none', () {
    final r = VersionService.parseRelease({
      'tag_name': 'v0.6.0',
      'html_url': 'https://github.com/Purukitto/Shinsoku/releases/tag/v0.6.0',
      'body': '### Added\n\n- **Updates** in the app',
      'assets': [
        {'name': 'update.json', 'browser_download_url': 'https://example.com/update.json'},
        {'name': 'broken'},
      ],
    })!;
    expect(r.version, '0.6.0');
    expect(r.assets, {'update.json': 'https://example.com/update.json'});
    expect(r.notes, contains('Updates'));
    expect(VersionService.parseRelease({'html_url': 'x'}), isNull);
  });

  test('versions compare by number, not as text', () {
    expect(VersionService.isNewer('0.10.0', '0.9.3'), isTrue);
    expect(VersionService.isNewer('0.6.0', '0.6.0'), isFalse);
    expect(VersionService.isNewer('0.6.0-beta', '0.5.9'), isTrue);
    expect(VersionService.isNewer('0.5.0', '0.6.0'), isFalse);
  });

  test('release notes become bullets without their Markdown', () {
    const notes = '''
### Added

- **Search your downloads.** The search box at the top now works: type part of a
  name, a site or a link.
- `Ctrl+F` jumps to it.

### Fixed

- A download paused at the moment its turn came could start anyway.
Version 0.4.0 was tagged but never released.
''';
    expect(noteBullets(notes), [
      'Search your downloads. The search box at the top now works: type part of a name, '
          'a site or a link.',
      'Ctrl+F jumps to it.',
      'A download paused at the moment its turn came could start anyway.',
    ]);
  });
}
