import 'dart:async';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../../../models/download_item.dart';
import '../../../models/format.dart';
import '../../../models/off_peak.dart';
import '../../../platform.dart';
import '../../../providers/downloads_provider.dart';
import '../../../providers/settings_provider.dart';
import '../../../rust/engine/download.dart' as rd;
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/bolt_icon.dart';
import '../../widgets/ext_chip.dart';
import '../../widgets/s_btn.dart';
import '../../widgets/s_toggle.dart';
import '../../widgets/segmented_control.dart';
import '../../widgets/volt_slider.dart';
import '../../widgets/pill.dart';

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
  final List<(TextEditingController, TextEditingController)> _headers = [];
  final _checksumCtrl = TextEditingController();

  // where it's saved: its name, a folder picked for it (else the default), and
  // what happens when the name is taken there
  final _nameCtrl = TextEditingController();
  String _plannedName = '';
  String? _folder;
  rd.Destination? _dest;
  late rd.NameConflict _rule = ref.read(settingsProvider).nameConflict == rd.NameConflict.overwrite
      ? rd.NameConflict.overwrite
      : rd.NameConflict.rename;
  Timer? _destDebounce;
  int _destAsk = 0;

  Timer? _debounce;
  rd.ProbeResult? _probe;
  bool _probing = false;
  String? _error;
  String _probedUrl = '';

  @override
  void initState() {
    super.initState();
    if (widget.initialUrl case final url?) {
      _ctrl.text = url;
      _scheduleProbe();
    } else if (widget.fromClipboard) {
      _prefillFromClipboard();
    }
    _ctrl.addListener(_onChanged);
    _nameCtrl.addListener(_onNameChanged);
  }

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
    for (final h in _headers) {
      h.$1.dispose();
      h.$2.dispose();
    }
    super.dispose();
  }

  List<(String, String)> _collectHeaders() {
    final out = <(String, String)>[];
    for (final h in _headers) {
      final name = h.$1.text.trim();
      if (name.isEmpty) continue;
      out.add((name, h.$2.text.trim()));
    }
    return out;
  }

  bool get _hasAdvanced => _collectHeaders().isNotEmpty || _checksumCtrl.text.trim().isNotEmpty;

  Widget _advancedDisclosure() {
    final c = context.colors;
    return InkWell(
      onTap: () => setState(() => _advanced = !_advanced),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Icon(
              _advanced ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 18,
              color: c.mid,
            ),
            const SizedBox(width: 6),
            Text('Advanced', style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13)),
            const Spacer(),
            if (!_advanced && _hasAdvanced) Text('Set', style: c.text.uiSm(color: c.accent)),
          ],
        ),
      ),
    );
  }

  Widget _advancedSection() {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Request headers', style: c.text.fieldLabel()),
          const SizedBox(height: 4),
          Text(
            'Sent with every request — e.g. Cookie, Referer, Authorization.',
            style: c.text.monoSm(color: c.low).copyWith(fontSize: 11),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < _headers.length; i++) _headerRow(i),
          Align(
            alignment: Alignment.centerLeft,
            child: SBtn(
              kind: BtnKind.ghost,
              size: BtnSize.sm,
              icon: Icons.add_rounded,
              onPressed: () =>
                  setState(() => _headers.add((TextEditingController(), TextEditingController()))),
              child: const Text('Add header'),
            ),
          ),
          const SizedBox(height: 18),
          Text('Expected checksum', style: c.text.fieldLabel()),
          const SizedBox(height: 8),
          _miniField(_checksumCtrl, 'SHA-256 or MD5 hex — verified after download'),
        ],
      ),
    );
  }

  Widget _headerRow(int i) {
    final h = _headers[i];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Expanded(flex: 4, child: _miniField(h.$1, 'Header')),
          const SizedBox(width: 8),
          Expanded(flex: 6, child: _miniField(h.$2, 'Value')),
          const SizedBox(width: 2),
          SIconBtn(
            icon: Icons.close_rounded,
            size: 34,
            tooltip: 'Remove',
            onPressed: () => setState(() {
              h.$1.dispose();
              h.$2.dispose();
              _headers.removeAt(i);
            }),
          ),
        ],
      ),
    );
  }

  Widget _miniField(TextEditingController ctrl, String hint) {
    final c = context.colors;
    return Container(
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.input,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TextField(
        controller: ctrl,
        style: c.text.monoBase().copyWith(fontSize: 12),
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: c.text.monoBase(color: c.low).copyWith(fontSize: 12),
          border: InputBorder.none,
          isDense: true,
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }

  /// The slider sits beside its label, or below it on a phone.
  Widget _connections(bool compact) {
    final c = context.colors;
    final label = Text(
      'Parallel connections',
      style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13),
    );
    final slider = VoltSlider(
      value: _conns,
      min: 1,
      max: 16,
      onChanged: (v) => setState(() => _conns = v),
      suffix: '×',
    );
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [label, const SizedBox(height: 8), slider],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        label,
        SizedBox(width: 230, child: slider),
      ],
    );
  }

  bool get _isUrl {
    final t = _ctrl.text.trim();
    return t.startsWith('http://') || t.startsWith('https://');
  }

  /// The probe flags an `.m3u8` link with this MIME (see `probe_url` in the core).
  bool get _isHls => _probe?.mimeType == 'application/vnd.apple.mpegurl';

  void _onChanged() {
    setState(() {}); // refresh button/placeholder state
    _scheduleProbe();
  }

  void _scheduleProbe() {
    _debounce?.cancel();
    final url = _ctrl.text.trim();
    if (!_isUrl) {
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
      final res = await ref.read(probeProvider)(url);
      if (!mounted || _ctrl.text.trim() != url) return;
      setState(() {
        _probe = res;
        _probedUrl = url;
        _probing = false;
        _dest = null;
        _plannedName = res.filename; // looked up just below, not again on the change
        _nameCtrl.text = res.filename;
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
      final String dir = folder ?? await ref.read(downloadDirProvider.future);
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

  Future<void> _pickFolder() async {
    final path = await FileSelectorPlatform.instance.getDirectoryPathWithOptions(
      FileDialogOptions(
        initialDirectory: _dest?.folder ?? _folder,
        confirmButtonText: 'Save here',
        canCreateDirectories: true,
      ),
    );
    if (path == null || path.isEmpty || !mounted) return;
    _setFolder(path);
  }

  void _setFolder(String? path) {
    setState(() => _folder = path);
    _planDest();
  }

  rd.SaveAs _saveAs(rd.ProbeResult probe) {
    final name = _nameCtrl.text.trim();
    return rd.SaveAs(
      filename: name.isEmpty || name == probe.filename ? null : name,
      folder: _folder,
      // the choice shown here; otherwise Settings decides
      onConflict: _dest?.taken == true ? _rule : null,
    );
  }

  Widget _nameField() {
    final c = context.colors;
    return Container(
      height: 34,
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

  /// The folder it lands in; on desktop any other folder can be picked.
  Widget _folderRow() {
    final c = context.colors;
    final folder = _dest?.folder ?? _folder ?? '';
    return Row(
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
              onPressed: () => _setFolder(null),
              child: const Text('Use default'),
            ),
          ],
          const SizedBox(width: 6),
          SBtn(size: BtnSize.sm, onPressed: _pickFolder, child: const Text('Change')),
        ],
      ],
    );
  }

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
                            child: TextField(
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
                    ] else ...[
                      Container(
                        height: 78,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _error != null ? c.danger.withValues(alpha: 0.5) : c.line,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            _error ?? (_probing ? 'Reading link…' : 'Awaiting a valid link…'),
                            style: c.text.monoSm(color: _error != null ? c.danger : c.low),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (!_isHls) ...[_connections(compact), const SizedBox(height: 10)],
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'Schedule for off-peak',
                            style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13),
                          ),
                        ),
                        SToggle(
                          value: _scheduled,
                          onChanged: (v) => setState(() => _scheduled = v),
                        ),
                      ],
                    ),
                    if (_scheduled) ...[
                      const SizedBox(height: 4),
                      Text(
                        scheduleHint(
                          ref.watch(settingsProvider.select((s) => s.offPeakHours)),
                          DateTime.now(),
                        ),
                        style: c.text.monoSm(color: c.low).copyWith(fontSize: 11),
                      ),
                    ],
                    const SizedBox(height: 10),
                    _advancedDisclosure(),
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
                                        headers: _collectHeaders(),
                                        title: null,
                                        scheduled: _scheduled,
                                        saveAs: _saveAs(probe),
                                      );
                                    } else {
                                      final cs = _checksumCtrl.text.trim();
                                      widget.onStart(
                                        url: url,
                                        connections: _conns.round(),
                                        headers: _collectHeaders(),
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
