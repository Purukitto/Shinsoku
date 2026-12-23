import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../models/links.dart';
import '../../../platform.dart';
import '../../../providers/downloads_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../rust/engine/download.dart' as rd;
import '../../../services/storage_service.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/bolt_icon.dart';
import '../../widgets/ext_chip.dart';
import '../../widgets/folder_row.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/segmented_control.dart';
import '../../widgets/pill.dart';
import 'add_parts.dart';

FileType _ftype(String s) => switch (s) {
  'video' => FileType.video,
  'archive' => FileType.archive,
  'app' => FileType.app,
  'audio' => FileType.audio,
  'image' => FileType.image,
  'doc' => FileType.doc,
  'iso' => FileType.iso,
  _ => FileType.unknown,
};

String _kindLabel(FileType t) => switch (t) {
  FileType.video => 'Video',
  FileType.archive => 'Archive',
  FileType.app => 'Application',
  FileType.audio => 'Audio',
  FileType.image => 'Image',
  FileType.doc => 'Document',
  FileType.iso => 'Disk image',
  _ => 'File',
};

class AddDownloadModal extends ConsumerStatefulWidget {
  const AddDownloadModal({
    super.key,
    required this.onStart,
    required this.onStartStream,
    this.fromClipboard = false,
    this.initialUrl,
    this.initialHeaders = const [],
    this.initialName,
    this.onSeveral,
  });

  final void Function({
    required String url,
    required int connections,
    required List<(String, String)> headers,
    String? expectedChecksum,
    required bool scheduled,
    required rd.SaveAs saveAs,
  })
  onStart;

  /// Routed instead of [onStart] when the link is an HLS (M3U8) stream.
  final void Function({
    required String url,
    required List<(String, String)> headers,
    String? title,
    required bool scheduled,
    required rd.SaveAs saveAs,
  })
  onStartStream;
  final bool fromClipboard;

  /// A link to start with, such as one another app shared. With [fromClipboard],
  /// it is the link already read from the clipboard, which isn't read again.
  final String? initialUrl;

  /// Headers [initialUrl] needs, such as the cookie and page a browser sends
  /// with it; they go in Request headers.
  final List<(String, String)> initialHeaders;

  /// The name the page gave [initialUrl]'s file, kept over the link's own.
  final String? initialName;

  /// Opens the dialog for several links, with the text typed or pasted here;
  /// called once this dialog has closed.
  final void Function(String text)? onSeveral;

  @override
  ConsumerState<AddDownloadModal> createState() => _AddDownloadModalState();
}

class _AddDownloadModalState extends ConsumerState<AddDownloadModal> {
  final _ctrl = TextEditingController();
  // Settings' Connections per download is the default; a download may go past it
  late double _conns = ref.read(settingsProvider).maxConnections.toDouble();
  bool _scheduled = false;

  // advanced: custom request headers + expected checksum
  bool _advanced = false;
  final _headers = HeaderList();
  final _checksumCtrl = TextEditingController();

  // where it's saved: its name, a folder picked for it (else the default), and
  // what happens when the name is taken there
  final _nameCtrl = TextEditingController();
  String _plannedName = '';
  PickedFolder? _folder;
  rd.Destination? _dest;
  late rd.NameConflict _rule = ref.read(settingsProvider).nameConflict == rd.NameConflict.overwrite
      ? rd.NameConflict.overwrite
      : rd.NameConflict.rename;
  Timer? _destDebounce;
  int _destAsk = 0;

  // links in the field, when it holds more than one or a pattern
  int _several = 0;

  Timer? _debounce;
  rd.ProbeResult? _probe;
  bool _probing = false;
  String? _error;
  String _probedUrl = '';

  /// The headers the last probe sent, to probe again when they change.
  String _probedHeaders = '';

  @override
  void initState() {
    super.initState();
    _headers.addAll(widget.initialHeaders);
    if (widget.initialUrl case final url?) {
      _ctrl.text = url;
      _scheduleProbe();
    } else if (widget.fromClipboard) {
      _prefillFromClipboard();
    }
    _ctrl.addListener(_onChanged);
    _nameCtrl.addListener(_onNameChanged);
    _headers.addListener(_onHeadersChanged);
    _checksumCtrl.addListener(_redraw);
  }

  /// A cookie or login typed in can change what the link serves.
  void _onHeadersChanged() {
    setState(() {});
    if (_headerKey != _probedHeaders && _probe != null) _scheduleProbe();
  }

  String get _headerKey => [for (final (k, v) in _headers.collect()) '$k:$v'].join('\n');

  void _redraw() => setState(() {});

  Future<void> _prefillFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text?.trim() ?? '';
    if (mounted && (t.startsWith('http://') || t.startsWith('https://'))) {
      _ctrl.text = t; // listener fires → probe is scheduled
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _destDebounce?.cancel();
    _ctrl.dispose();
    _nameCtrl.dispose();
    _checksumCtrl.dispose();
    _headers.removeListener(_onHeadersChanged);
    _headers.dispose();
    super.dispose();
  }

  bool get _hasAdvanced => _headers.collect().isNotEmpty || _checksumCtrl.text.trim().isNotEmpty;

  Widget _advancedSection() {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HeaderFields(headers: _headers),
          const SizedBox(height: 18),
          Text('Expected checksum', style: c.text.fieldLabel()),
          const SizedBox(height: 8),
          SmallField(
            controller: _checksumCtrl,
            hint: 'SHA-256 or MD5 hex — verified after download',
          ),
        ],
      ),
    );
  }

  bool get _isUrl {
    final t = _ctrl.text.trim();
    return t.startsWith('http://') || t.startsWith('https://');
  }

  /// Why what's in the field can't be downloaded, when it's an address of
  /// another kind: one a web page made for itself, say, or a magnet link.
  String? get _notHttp {
    final t = _ctrl.text.trim();
    final kind = RegExp(r'^([a-z][a-z0-9+.-]*):', caseSensitive: false).firstMatch(t)?.group(1);
    // "example.com:8080" is a host still being typed
    if (_isUrl || kind == null || kind.contains('.') || 'https'.startsWith(kind.toLowerCase())) {
      return null;
    }
    return switch (kind.toLowerCase()) {
      'blob' || 'data' => 'That file exists only inside the web page, so it can’t be downloaded.',
      final k => 'Shinsoku downloads http and https links, not $k: ones.',
    };
  }

  /// The probe flags an `.m3u8` link with this MIME (see `probe_url` in the core).
  bool get _isHls => _probe != null && _isHlsResult(_probe!);

  static bool _isHlsResult(rd.ProbeResult p) => p.mimeType == 'application/vnd.apple.mpegurl';

  void _onChanged() {
    final text = _ctrl.text.trim();
    final several = widget.onSeveral == null || !(text.contains(_gap) || hasPattern(text))
        ? 0
        : scanLinks(text).links.length;
    setState(() => _several = several > 1 ? several : 0);
    _scheduleProbe();
  }

  /// To the dialog for several links, with [text].
  void _toSeveral(String text) {
    Navigator.pop(context);
    widget.onSeveral!(text);
  }

  /// Ctrl+V of several links opens the dialog for them. Anything else is
  /// pasted as usual, without line breaks, as a one-line field does.
  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted || text.isEmpty) return;
    if (widget.onSeveral != null && scanLinks(text).links.length > 1) {
      _toSeveral(text);
      return;
    }
    final v = _ctrl.value;
    final at = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    _ctrl.value = v.replaced(at, text.replaceAll(_lineBreak, ''));
  }

  void _scheduleProbe() {
    _debounce?.cancel();
    final url = _ctrl.text.trim();
    if (!_isUrl || _several > 0) {
      setState(() {
        _probe = null;
        _error = null;
        _probing = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 550), () => _probe2(url));
  }

  Future<void> _probe2(String url) async {
    setState(() {
      _probing = true;
      _error = null;
    });
    try {
      _probedHeaders = _headerKey;
      final res = await ref.read(probeProvider)(url, _headers.collect());
      if (!mounted || _ctrl.text.trim() != url) return;
      // a browser names the file from the page's own download, which a HEAD
      // request may not be told
      final given = url == widget.initialUrl ? widget.initialName?.trim() ?? '' : '';
      final name = given.isNotEmpty && !_isHlsResult(res) ? given : res.filename;
      setState(() {
        _probe = res;
        _probedUrl = url;
        _probing = false;
        _dest = null;
        _plannedName = name; // looked up just below, not again on the change
        _nameCtrl.text = name;
      });
      _planDest();
    } catch (_) {
      if (!mounted || _ctrl.text.trim() != url) return;
      setState(() {
        _probe = null;
        _error = 'Could not read this link';
        _probing = false;
      });
    }
  }

  void _onNameChanged() {
    if (_nameCtrl.text == _plannedName) return; // the cursor moved
    _destDebounce?.cancel();
    _destDebounce = Timer(const Duration(milliseconds: 250), _planDest);
  }

  /// The name to save under: what's typed, else the link's own.
  String get _name {
    final typed = _nameCtrl.text.trim();
    return typed.isEmpty ? (_probe?.filename ?? '') : typed;
  }

  /// Look up the folder it lands in and whether the name is free there.
  Future<void> _planDest() async {
    final probe = _probe;
    if (probe == null) return;
    final ask = ++_destAsk;
    _plannedName = _nameCtrl.text;
    final folder = _folder;
    try {
      final String dir = folder?.path ?? await ref.read(downloadDirProvider.future);
      final d = await ref.read(destinationProvider)(
        dir: dir,
        name: _name,
        mimeType: probe.mimeType,
        folderChosen: folder != null,
      );
      if (mounted && ask == _destAsk) setState(() => _dest = d);
    } catch (_) {
      if (mounted && ask == _destAsk) setState(() => _dest = null);
    }
  }

  void _setFolder(PickedFolder? folder) {
    setState(() => _folder = folder);
    _planDest();
  }

  rd.SaveAs _saveAs(rd.ProbeResult probe) {
    final name = _nameCtrl.text.trim();
    return rd.SaveAs(
      filename: name.isEmpty || name == probe.filename ? null : name,
      folder: _folder?.path,
      // the choice shown here; otherwise Settings decides
      onConflict: _dest?.taken == true ? _rule : null,
      moveTo: _folder?.moveTo,
    );
  }

  Widget _nameField() {
    final c = context.colors;
    return Container(
      height: isTouch(context) ? touchTarget : 34,
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: c.input,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: TextField(
        controller: _nameCtrl,
        style: c.text.uiBase(weight: FontWeight.w500),
        decoration: InputDecoration(
          hintText: 'File name',
          hintStyle: c.text.uiBase(color: c.low),
          border: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }

  /// The folder it lands in, and any other folder.
  Widget _folderRow() =>
      SaveFolderRow(picked: _folder, folder: _dest?.folder, onChanged: _setFolder);

  /// When a file with this name is already there: keep both, or replace it.
  Widget _takenNotice(rd.Destination dest) {
    final c = context.colors;
    final message = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.info_outline_rounded, size: 15, color: c.amber),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            'A file with this name is already there',
            style: c.text.uiBase(color: c.amber).copyWith(fontSize: 13),
          ),
        ),
      ],
    );
    final choice = SSegmented<rd.NameConflict>(
      options: const [
        SOption(value: rd.NameConflict.rename, label: 'Keep both'),
        SOption(value: rd.NameConflict.overwrite, label: 'Replace'),
      ],
      value: _rule,
      onChanged: (v) => setState(() => _rule = v),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // side by side where there's room, so the dialog stays short
          if (isCompact(context)) ...[
            message,
            const SizedBox(height: 10),
            choice,
          ] else
            Row(
              children: [
                Expanded(child: message),
                const SizedBox(width: 12),
                choice,
              ],
            ),
          const SizedBox(height: 6),
          Text(
            _rule == rd.NameConflict.overwrite
                ? 'Replaces it once this one finishes'
                : 'Saves this one as ${dest.freeName}',
            style: c.text.monoSm(color: c.low).copyWith(fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _linkField(SColors c) => TextField(
    controller: _ctrl,
    autofocus: true,
    style: c.text.monoBase().copyWith(fontSize: 12.5),
    decoration: InputDecoration(
      hintText: 'Paste a URL (http/https)…',
      hintStyle: c.text.monoBase(color: c.low).copyWith(fontSize: 12.5),
      border: InputBorder.none,
      isDense: true,
      contentPadding: EdgeInsets.zero,
    ),
  );

  Widget _severalButton() => SBtn(
    kind: BtnKind.plain,
    size: BtnSize.sm,
    icon: Icons.playlist_add_rounded,
    onPressed: () => _toSeveral(_ctrl.text.trim()),
    child: const Text('Several links'),
  );

  /// In place of the file card when the field holds several links.
  Widget _severalOffer(SColors c) => Container(
    height: 78,
    padding: const EdgeInsets.symmetric(horizontal: 16),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.line),
    ),
    child: Row(
      children: [
        Icon(Icons.playlist_add_rounded, size: 18, color: c.mid),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            '${fmtCount(_several)} links in this text',
            style: c.text.uiBase(),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        SBtn(
          kind: BtnKind.solid,
          size: BtnSize.sm,
          onPressed: () => _toSeveral(_ctrl.text.trim()),
          child: const Text('Add them all'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final probe = _probe;
    final ready = probe != null && _probedUrl == _ctrl.text.trim();

    final compact = isCompact(context);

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
            // header
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
              child: Row(
                children: [
                  BoltIcon(size: 16),
                  const SizedBox(width: 10),
                  Text('New download', style: c.text.uiLg()),
                  const Spacer(),
                  // a phone has it under the link instead
                  if (widget.onSeveral != null && !compact) ...[
                    _severalButton(),
                    const SizedBox(width: 4),
                  ],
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
                    if (widget.fromClipboard) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: c.accentWash,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: c.accent.withValues(alpha: 0.22)),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.content_paste_rounded, size: 15, color: c.accent),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Link detected on your clipboard',
                                style: c.text.uiBase(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    Text('Link', style: c.text.fieldLabel()),
                    const SizedBox(height: 8),
                    Container(
                      height: 44,
                      decoration: BoxDecoration(
                        color: c.input,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.line),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          Icon(Icons.link_rounded, size: 16, color: c.low),
                          const SizedBox(width: 10),
                          Expanded(
                            child: CallbackShortcuts(
                              bindings: {
                                if (isDesktop && widget.onSeveral != null)
                                  const SingleActivator(LogicalKeyboardKey.keyV, control: true):
                                      _paste,
                              },
                              child: _linkField(c),
                            ),
                          ),
                          if (_probing)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2, color: c.accent),
                            ),
                        ],
                      ),
                    ),
                    if (widget.onSeveral != null && compact)
                      Align(alignment: Alignment.centerRight, child: _severalButton())
                    else
                      const SizedBox(height: 16),
                    if (ready) ...[
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: c.bg1,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: c.line),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                ExtChip(
                                  name: probe.filename,
                                  type: _ftype(probe.fileType),
                                  size: 46,
                                  active: true,
                                ),
                                const SizedBox(width: 13),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      // on a phone it gets a line of its own, below
                                      if (!compact) ...[_nameField(), const SizedBox(height: 5)],
                                      Text(
                                        _isHls
                                            ? '${_kindLabel(_ftype(probe.fileType))} · HLS stream · highest quality'
                                            : '${_kindLabel(_ftype(probe.fileType))} · '
                                                  '${probe.totalBytes > BigInt.zero ? fmtBytes(probe.totalBytes.toInt()) : "unknown size"}',
                                        style: c.text.monoSm(),
                                      ),
                                    ],
                                  ),
                                ),
                                if (_isHls || probe.resumable) const SizedBox(width: 10),
                                if (_isHls)
                                  Pill(
                                    tone: PillTone.volt,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: const [
                                        Icon(Icons.playlist_play_rounded, size: 12),
                                        SizedBox(width: 5),
                                        Text('Stream'),
                                      ],
                                    ),
                                  )
                                else if (probe.resumable)
                                  Pill(
                                    tone: PillTone.mint,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: const [
                                        Icon(Icons.check_rounded, size: 11),
                                        SizedBox(width: 5),
                                        Text('Resumable'),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                            if (compact) ...[const SizedBox(height: 12), _nameField()],
                            Container(
                              height: 1,
                              color: c.line,
                              margin: const EdgeInsets.symmetric(vertical: 12),
                            ),
                            _folderRow(),
                          ],
                        ),
                      ),
                      if (_dest case final dest? when dest.taken) _takenNotice(dest),
                    ] else if (_several > 0) ...[
                      _severalOffer(c),
                    ] else ...[
                      Container(
                        constraints: const BoxConstraints(minHeight: 78),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _error != null ? c.danger.withValues(alpha: 0.5) : c.line,
                          ),
                        ),
                        child: Text(
                          _error ??
                              _notHttp ??
                              (_probing ? 'Reading link…' : 'Awaiting a valid link…'),
                          textAlign: TextAlign.center,
                          style: _notHttp != null
                              ? c.text.uiBase(color: c.amber)
                              : c.text.monoSm(color: _error != null ? c.danger : c.low),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (!_isHls) ...[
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
                      set: _hasAdvanced,
                      onTap: () => setState(() => _advanced = !_advanced),
                    ),
                    if (_advanced) _advancedSection(),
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
                            disabled: !ready,
                            onPressed: !ready
                                ? null
                                : () {
                                    final url = _ctrl.text.trim();
                                    if (_isHls) {
                                      widget.onStartStream(
                                        url: url,
                                        headers: _headers.collect(),
                                        title: null,
                                        scheduled: _scheduled,
                                        saveAs: _saveAs(probe),
                                      );
                                    } else {
                                      final cs = _checksumCtrl.text.trim();
                                      widget.onStart(
                                        url: url,
                                        connections: _conns.round(),
                                        headers: _headers.collect(),
                                        expectedChecksum: cs.isEmpty ? null : cs,
                                        scheduled: _scheduled,
                                        saveAs: _saveAs(probe),
                                      );
                                    }
                                    Navigator.pop(context);
                                  },
                            child: Text(_scheduled ? 'Schedule download' : 'Download now'),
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
}

final _gap = RegExp(r'\s');
final _lineBreak = RegExp(r'[\r\n]');
