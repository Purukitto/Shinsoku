import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../models/links.dart';
import '../../../platform.dart';
import '../../../providers/downloads_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/bolt_icon.dart';
import '../../widgets/ext_chip.dart';
import '../../widgets/pill.dart';
import '../../widgets/s_btn.dart';
import 'add_parts.dart';

/// Starts the downloads the dialog for several links lists.
typedef StartMany =
    void Function({
      required List<String> urls,
      required int connections,
      required List<(String, String)> headers,
      required bool scheduled,
      String? folder,
    });

/// Adds several links at once: typed or pasted one per line, taken from any
/// text, the clipboard or a text file, with `[1-20]` in a link for a series.
class AddManyModal extends ConsumerStatefulWidget {
  const AddManyModal({super.key, required this.onStart, this.initialText = ''});

  final StartMany onStart;

  /// Text to begin with, such as what was pasted into the Add dialog.
  final String initialText;

  @override
  ConsumerState<AddManyModal> createState() => _AddManyModalState();
}

class _AddManyModalState extends ConsumerState<AddManyModal> {
  late final _text = TextEditingController(text: widget.initialText);
  late LinkScan _scan = scanLinks(widget.initialText);
  Timer? _debounce;

  // links left out from the list below the text
  final Set<String> _dropped = {};

  // what Paste or Open found, until the text changes again
  String? _note;
  bool _noteBad = false;
  String _noteFor = '';

  late double _conns = ref.read(settingsProvider).maxConnections.toDouble();
  bool _scheduled = false;
  String? _folder;
  bool _advanced = false;
  final _headers = HeaderList();

  @override
  void initState() {
    super.initState();
    _text.addListener(_onText);
    _headers.addListener(_redraw);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    _headers.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  void _onText() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      setState(() {
        _scan = scanLinks(_text.text);
        if (_text.text != _noteFor) _note = null;
      });
    });
  }

  void _say(String note, {bool bad = false}) => setState(() {
    _note = note;
    _noteBad = bad;
    _noteFor = _text.text;
  });

  Future<void> _pasteLinks() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    _take(linkTokens(text), from: 'the clipboard');
  }

  Future<void> _openFile() async {
    final file = await FileSelectorPlatform.instance.openFile(
      acceptedTypeGroups: [
        const XTypeGroup(label: 'Text', extensions: _textTypes, mimeTypes: ['text/*']),
        if (isDesktop) const XTypeGroup(label: 'All files'),
      ],
    );
    if (file == null || !mounted) return;
    try {
      if (await file.length() > _maxFile) {
        _say('${file.name} is too big to look through', bad: true);
        return;
      }
      _take(linkTokens(_decode(await file.readAsBytes())), from: file.name);
    } catch (_) {
      _say('Could not read ${file.name}', bad: true);
    }
  }

  /// Puts [links] at the end of the text, one per line.
  void _take(List<String> links, {required String from}) {
    if (!mounted) return;
    if (links.isEmpty) {
      _say('No links in $from', bad: true);
      return;
    }
    final before = _text.text;
    final gap = before.isEmpty || before.endsWith('\n') ? '' : '\n';
    final text = '$before$gap${links.join('\n')}\n';
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _say('${_links(links.length)} from $from');
  }

  Future<void> _pickFolder() async {
    final path = await FileSelectorPlatform.instance.getDirectoryPathWithOptions(
      FileDialogOptions(
        initialDirectory: _folder,
        confirmButtonText: 'Save here',
        canCreateDirectories: true,
      ),
    );
    if (path == null || path.isEmpty || !mounted) return;
    setState(() => _folder = path);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final compact = isCompact(context);
    final links = [
      for (final l in _scan.links)
        if (!_dropped.contains(l)) l,
    ];
    final n = links.length;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: compact ? const EdgeInsets.symmetric(horizontal: 12, vertical: 24) : null,
      child: Container(
        width: 560,
        decoration: BoxDecoration(
          color: c.bg1,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.lineHi),
          boxShadow: const [
            BoxShadow(color: Color(0x80000000), blurRadius: 40, offset: Offset(0, 16)),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
              child: Row(
                children: [
                  BoltIcon(size: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Several links',
                      style: c.text.uiLg(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SIconBtn(icon: Icons.close_rounded, onPressed: () => Navigator.pop(context)),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Links', style: c.text.fieldLabel()),
                    const SizedBox(height: 8),
                    _textBox(c, compact),
                    const SizedBox(height: 8),
                    _sources(c, compact),
                    const SizedBox(height: 16),
                    _summary(c, n),
                    const SizedBox(height: 8),
                    _list(c, links, compact),
                    ..._notes(c, links),
                    const SizedBox(height: 14),
                    _folderRow(c),
                    const SizedBox(height: 16),
                    if (links.any((l) => !isStreamLink(l))) ...[
                      ConnectionsField(value: _conns, onChanged: (v) => setState(() => _conns = v)),
                      const SizedBox(height: 10),
                    ],
                    ScheduleField(
                      value: _scheduled,
                      onChanged: (v) => setState(() => _scheduled = v),
                    ),
                    const SizedBox(height: 10),
                    AdvancedToggle(
                      open: _advanced,
                      set: _headers.collect().isNotEmpty,
                      onTap: () => setState(() => _advanced = !_advanced),
                    ),
                    if (_advanced)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: HeaderFields(headers: _headers),
                      ),
                    const SizedBox(height: 22),
                    Row(
                      children: [
                        Expanded(
                          child: SBtn(
                            kind: BtnKind.ghost,
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Cancel'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: SBtn(
                            kind: BtnKind.primary,
                            icon: Icons.bolt_rounded,
                            disabled: n == 0,
                            onPressed: n == 0 ? null : () => _start(links),
                            child: Text(_startLabel(n)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _start(List<String> links) {
    widget.onStart(
      urls: links,
      connections: _conns.round(),
      headers: _headers.collect(),
      scheduled: _scheduled,
      folder: _folder,
    );
    Navigator.pop(context);
  }

  String _startLabel(int n) {
    if (n == 0) return 'Download';
    final count = fmtCount(n);
    if (_scheduled) return n == 1 ? 'Schedule 1 download' : 'Schedule $count downloads';
    return n == 1 ? 'Download 1 file' : 'Download $count files';
  }

  Widget _textBox(SColors c, bool compact) => Container(
    decoration: BoxDecoration(
      color: c.input,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: c.line),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    child: TextField(
      controller: _text,
      autofocus: widget.initialText.isEmpty,
      keyboardType: TextInputType.multiline,
      minLines: compact ? 3 : 4,
      maxLines: compact ? 5 : 6,
      style: c.text.monoBase().copyWith(fontSize: 12.5, height: 1.5),
      decoration: InputDecoration(
        hintText: 'Paste links, one per line, or any text that has links in it',
        hintMaxLines: 2,
        hintStyle: c.text.monoBase(color: c.low).copyWith(fontSize: 12.5, height: 1.5),
        border: InputBorder.none,
        isDense: true,
        contentPadding: EdgeInsets.zero,
      ),
    ),
  );

  /// How to write a series, and the buttons that bring links in.
  Widget _sources(SColors c, bool compact) {
    final hint = Text(
      '[1-20], [01-20] or [a-z] in a link makes one for each',
      style: c.text.monoSm(color: c.low).copyWith(fontSize: 11),
    );
    final buttons = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        SBtn(
          kind: BtnKind.ghost,
          size: BtnSize.sm,
          icon: Icons.content_paste_rounded,
          onPressed: _pasteLinks,
          child: const Text('Paste links'),
        ),
        SBtn(
          kind: BtnKind.ghost,
          size: BtnSize.sm,
          icon: Icons.description_outlined,
          onPressed: _openFile,
          child: const Text('Open a file'),
        ),
      ],
    );
    final note = _note;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (compact) ...[
          hint,
          const SizedBox(height: 10),
          buttons,
        ] else
          Row(
            children: [
              Expanded(child: hint),
              const SizedBox(width: 12),
              buttons,
            ],
          ),
        if (note != null) ...[
          const SizedBox(height: 8),
          Text(note, style: c.text.uiSm(color: _noteBad ? c.amber : c.mid)),
        ],
      ],
    );
  }

  /// "24 links · 2 repeats left out", and a way back for links left out.
  Widget _summary(SColors c, int n) {
    final parts = [
      _links(n),
      if (_scan.repeats > 0) '${fmtCount(_scan.repeats)} repeated',
      if (_dropped.isNotEmpty) '${fmtCount(_dropped.length)} left out',
    ];
    return Row(
      children: [
        Expanded(
          child: Text(parts.join(' · '), style: c.text.monoSm(color: c.mid)),
        ),
        if (_dropped.isNotEmpty)
          SBtn(
            kind: BtnKind.plain,
            size: BtnSize.sm,
            onPressed: () => setState(_dropped.clear),
            child: const Text('Put back'),
          ),
      ],
    );
  }

  Widget _list(SColors c, List<String> links, bool compact) {
    if (links.isEmpty) {
      return Container(
        height: 64,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.line),
        ),
        child: Text(
          _text.text.trim().isEmpty ? 'No links yet' : 'No links in this text',
          style: c.text.monoSm(color: c.low),
        ),
      );
    }
    return Container(
      height: _rowH * math.min(links.length, 4) + 2,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: ListView.builder(
          itemCount: links.length,
          itemExtent: _rowH,
          itemBuilder: (context, i) => _row(c, links[i], i, compact),
        ),
      ),
    );
  }

  /// A phone leaves out the site, for room for the name.
  Widget _row(SColors c, String link, int i, bool compact) {
    final name = linkFileName(link);
    return Container(
      color: i.isOdd ? c.zebra : null,
      padding: const EdgeInsets.only(left: 10, right: 4),
      child: Row(
        children: [
          ExtChip(name: name, type: FileType.unknown, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(name, style: c.text.uiBase(), maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          if (isStreamLink(link)) ...[
            const SizedBox(width: 8),
            const Pill(tone: PillTone.volt, child: Text('Stream')),
          ],
          if (!compact) ...[
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                linkHost(link),
                style: c.text.monoSm(color: c.low),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
          SIconBtn(
            icon: Icons.close_rounded,
            size: 28,
            tooltip: 'Leave out',
            onPressed: () => setState(() => _dropped.add(link)),
          ),
        ],
      ),
    );
  }

  /// When the list stops short, and when names repeat.
  List<Widget> _notes(SColors c, List<String> links) {
    final seen = <String>{};
    final shared = links.any((l) => !seen.add(linkFileName(l).toLowerCase()));
    Widget note(String text, Color color) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(text, style: c.text.monoSm(color: color).copyWith(fontSize: 11)),
    );
    return [
      if (_scan.capped)
        note('Takes the first ${fmtCount(maxBatch)}; add the rest after these', c.amber),
      if (shared) note('Files with the same name are all kept, as name (1), name (2)…', c.low),
    ];
  }

  /// The folder they go to; on desktop any other folder can be picked.
  Widget _folderRow(SColors c) {
    final folder = _folder ?? ref.watch(downloadDirProvider).value ?? '';
    final sorted = _folder == null && ref.watch(settingsProvider.select((s) => s.categorize));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.folder_outlined, size: 15, color: c.low),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                folder.isEmpty ? '…' : folder,
                style: c.text.monoSm(color: c.mid),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isDesktop) ...[
              if (_folder != null) ...[
                const SizedBox(width: 6),
                SBtn(
                  kind: BtnKind.plain,
                  size: BtnSize.sm,
                  onPressed: () => setState(() => _folder = null),
                  child: const Text('Use default'),
                ),
              ],
              const SizedBox(width: 6),
              SBtn(size: BtnSize.sm, onPressed: _pickFolder, child: const Text('Change')),
            ],
          ],
        ),
        if (sorted) ...[
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.only(left: 23),
            child: Text(
              'Sorted into folders by type',
              style: c.text.monoSm(color: c.low).copyWith(fontSize: 11),
            ),
          ),
        ],
      ],
    );
  }
}

String _links(int n) => n == 1 ? '1 link' : '${fmtCount(n)} links';

const _rowH = 36.0;

/// Larger files are unlikely to be lists of links, and slow to look through.
const _maxFile = 16 << 20;

const _textTypes = ['txt', 'csv', 'tsv', 'htm', 'html', 'md', 'log'];

/// Text in UTF-8, or UTF-16 when it starts with a byte order mark, as Notepad
/// saves "Unicode".
String _decode(Uint8List b) {
  if (b.length >= 2 && (b[0] == 0xFF && b[1] == 0xFE || b[0] == 0xFE && b[1] == 0xFF)) {
    final little = b[0] == 0xFF;
    return String.fromCharCodes([
      for (var i = 2; i + 1 < b.length; i += 2)
        little ? b[i] | b[i + 1] << 8 : b[i] << 8 | b[i + 1],
    ]);
  }
  return utf8.decode(b, allowMalformed: true);
}
