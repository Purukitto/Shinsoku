import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';
import '../../models/box_commands.dart';
import '../../models/download_item.dart';
import '../../models/format.dart';
import '../../models/links.dart';
import '../../models/list_query.dart';
import '../../models/off_peak.dart';
import '../../providers/capture_provider.dart';
import '../../providers/downloads_provider.dart';
import '../../providers/list_provider.dart';
import '../../providers/quick_add_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/toast_provider.dart';
import '../../providers/version_provider.dart';
import '../../services/tray_service.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../download_actions.dart';
import '../widgets/key_caps.dart';
import '../widgets/list_tools.dart';
import '../widgets/logo.dart';
import '../widgets/s_btn.dart';
import '../widgets/segmented_control.dart';
import '../widgets/whats_new_bar.dart';
import 'screens/active_screen.dart';
import 'screens/detail_screen.dart';
import 'screens/completed_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/empty_screen.dart';
import 'modals/add_many_modal.dart';
import 'modals/action_panel.dart';
import 'modals/add_modal.dart';
import 'modals/pair_prompt.dart';

enum _DesktopView { active, completed, settings }

/// Width of the sidebar, and of the right-hand pane that shows one download.
const _sidebarW = 232.0;
const _paneW = 320.0;

class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  _DesktopView _view = _DesktopView.active;

  /// The download the right-hand pane shows; null closes the pane.
  String? _selectedId;
  bool _showClipBanner = false;
  Timer? _clipTimer;
  String? _lastClip;
  final _searchFocus = FocusNode(debugLabel: 'search');

  /// The window's own focus: where the list's keys work.
  final _keysFocus = FocusNode(debugLabel: 'list keys');

  /// Messages over the page, clear of the sidebar and the status bar.
  final _pageMessages = GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    // Poll the clipboard while monitoring is on, surfacing the capture banner
    // for each fresh link. Polling is the only option — desktop has no
    // clipboard-change event — and the platform read runs only while enabled.
    _clipTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) => _pollClipboard());
    _pollClipboard();
    // holds the quick add key while Settings has it on
    ref.read(quickAddKeyProvider);
    TrayService.instance.onQuickAdd = _quickAdd;
  }

  @override
  void dispose() {
    _clipTimer?.cancel();
    if (TrayService.instance.onQuickAdd == _quickAdd) TrayService.instance.onQuickAdd = null;
    _searchFocus.dispose();
    _keysFocus.dispose();
    super.dispose();
  }

  Future<void> _pollClipboard() async {
    if (!ref.read(settingsProvider).clipboardMonitor) {
      if (_showClipBanner) setState(() => _showClipBanner = false);
      return;
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text?.trim() ?? '';
    if (t == _lastClip) return; // value unchanged since last seen / dismissal
    _lastClip = t;
    if (mounted) setState(() => _showClipBanner = isLink(t));
  }

  void _navigate(_DesktopView view) => setState(() => _view = view);

  /// Downloading, showing only [state], or every state when null.
  void _openActive(ActiveState? state) {
    ref.read(listFilterProvider.notifier).setState(state);
    _navigate(_DesktopView.active);
  }

  /// Completed, showing only [kind], or every kind when null.
  void _openCompleted(FileKind? kind) {
    ref.read(listFilterProvider.notifier).setKind(kind);
    _navigate(_DesktopView.completed);
  }

  /// Ctrl+F: to the search box, from a list (Downloading, unless on one).
  void _focusSearch() {
    if (_view == _DesktopView.settings) _navigate(_DesktopView.active);
    WidgetsBinding.instance.addPostFrameCallback((_) => _searchFocus.requestFocus());
  }

  /// Typing a search from Settings shows Downloading, which it searches.
  void _onSearchTyped() {
    if (_view == _DesktopView.settings) _navigate(_DesktopView.active);
  }

  void _select(String id) {
    setState(() => _selectedId = id);
    // the list's keys work again after a click on a row
    _keysFocus.requestFocus();
  }

  /// The selected download, while Downloading shows it.
  DownloadItem? get _selected {
    final id = _selectedId;
    if (id == null || _view != _DesktopView.active) return null;
    for (final it in ref.read(downloadsProvider)) {
      if (it.id == id) return it;
    }
    return null;
  }

  /// Ctrl K: every action for the selected download; with none selected, the
  /// search box, where the commands are.
  void _openActions() {
    final it = _selected;
    if (it == null) {
      _focusSearch();
      return;
    }
    showActionPanel(context, title: it.name, actions: downloadActions(it, ref));
  }

  /// Up or down the Downloading list by [step]; from nothing selected, the
  /// first or last download.
  void _moveSelection(int step) {
    final ids = ref.read(visibleDownloadIdsProvider);
    if (ids.isEmpty) return;
    final at = _selectedId == null ? -1 : ids.indexOf(_selectedId!);
    final next = at < 0 ? (step > 0 ? 0 : ids.length - 1) : (at + step).clamp(0, ids.length - 1);
    setState(() => _selectedId = ids[next]);
  }

  /// Whether the keyboard is typing into a text field just now.
  static bool get _typing {
    final at = FocusManager.instance.primaryFocus?.context;
    return at != null &&
        (at.widget is EditableText || at.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    bool hit(SingleActivator a) => a.accepts(e, keys);
    if (hit(const SingleActivator(LogicalKeyboardKey.keyF, control: true))) {
      _focusSearch();
      return KeyEventResult.handled;
    }
    if (hit(_actionsKey)) {
      _openActions();
      return KeyEventResult.handled;
    }
    // the rest only where nothing else takes keys: not a text field, a button
    if (_typing || FocusManager.instance.primaryFocus != _keysFocus) {
      return KeyEventResult.ignored;
    }
    if (_view != _DesktopView.active) return KeyEventResult.ignored;
    if (hit(const SingleActivator(LogicalKeyboardKey.arrowDown))) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (hit(const SingleActivator(LogicalKeyboardKey.arrowUp))) {
      _moveSelection(-1);
      return KeyEventResult.handled;
    }
    final it = _selected;
    if (it == null) return KeyEventResult.ignored;
    if (hit(const SingleActivator(LogicalKeyboardKey.escape))) {
      setState(() => _selectedId = null);
      return KeyEventResult.handled;
    }
    for (final a in downloadActions(it, ref).nonNulls) {
      if (a.keys != null && hit(a.keys!)) {
        a.run(context);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _showAddModal({bool fromClipboard = false, String? url}) {
    setState(() => _showClipBanner = false);
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (_) => AddDownloadModal(
        fromClipboard: fromClipboard,
        initialUrl: url,
        onSeveral: (text) => _showAddMany(text: text),
        onStart:
            ({
              required url,
              required connections,
              required headers,
              expectedChecksum,
              required scheduled,
              required saveAs,
            }) {
              ref
                  .read(downloadsProvider.notifier)
                  .add(
                    url: url,
                    connections: connections,
                    headers: headers,
                    expectedChecksum: expectedChecksum,
                    scheduled: scheduled,
                    saveAs: saveAs,
                  );
              _navigate(_DesktopView.active);
            },
        onStartStream:
            ({required url, required headers, title, required scheduled, required saveAs}) {
              ref
                  .read(downloadsProvider.notifier)
                  .addStream(
                    url: url,
                    headers: headers,
                    title: title,
                    scheduled: scheduled,
                    saveAs: saveAs,
                  );
              _navigate(_DesktopView.active);
            },
      ),
    );
  }

  void _showAddMany({String text = ''}) {
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (_) => AddManyModal(
        initialText: text,
        onStart:
            ({required urls, required connections, required headers, required scheduled, folder}) {
              ref
                  .read(downloadsProvider.notifier)
                  .addMany(
                    urls: urls,
                    connections: connections,
                    headers: headers,
                    scheduled: scheduled,
                    folder: folder,
                  );
              _navigate(_DesktopView.active);
            },
      ),
    );
  }

  /// The quick add key, pressed in any app: the window is up by now. Add
  /// opens with the copied link, or Several links with several.
  Future<void> _quickAdd() async {
    if (!mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    if (linkTokens(text).isNotEmpty && scanLinks(text).links.length > 1) {
      _showAddMany(text: text);
    } else {
      _showAddModal(fromClipboard: isLink(text));
    }
  }

  /// What the search box runs, besides downloading a link pasted into it.
  List<BoxCommand> get _commands {
    final downloads = ref.read(downloadsProvider.notifier);
    return [
      BoxCommand('Add URL', _showAddModal, words: 'new download link'),
      BoxCommand('Add several links', _showAddMany, words: 'batch list pattern import file'),
      BoxCommand('Pause all', downloads.pauseAll, words: 'stop'),
      BoxCommand('Resume all', downloads.resumeAll, words: 'start continue retry'),
      BoxCommand('Show Downloading', () => _openActive(null), words: 'running list'),
      BoxCommand('Show Completed', () => _openCompleted(null), words: 'finished done'),
      BoxCommand(
        'Open Settings',
        () => _navigate(_DesktopView.settings),
        words: 'preferences options',
      ),
    ];
  }

  /// A link pasted into the search box: one goes to the Add dialog, several
  /// to the dialog for several links.
  void _addFromBox(String text, int count) {
    if (count == 1) {
      _showAddModal(url: findLink(text) ?? text);
    } else {
      _showAddMany(text: text);
    }
  }

  /// A browser asked to be let in: come up and ask the user.
  Future<void> _askToPair(String browser, String code) async {
    await TrayService.instance.showFromTray();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      builder: (_) => PairPrompt(browser: browser, code: code),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(capturePairAskProvider, (_, next) {
      if (next case AsyncData(value: final ask?)) _askToPair(ask.browser, ask.code);
    });
    // a downloaded update waits at the top of the tray menu too
    ref.listen(
      updateProvider.select((u) => u.stage == UpdateStage.ready ? u.version : null),
      (_, version) => TrayService.instance.setUpdate(
        version,
        version == null ? null : ref.read(updateProvider.notifier).restartToUpdate,
      ),
    );
    ref.listen(updateProvider.select((u) => u.justUpdated), (_, just) {
      if (!just) return;
      final version = ref.read(updateProvider).newIn;
      ref.read(updateProvider.notifier).ackJustUpdated();
      _pageMessages.currentState?.showSnackBar(
        whatsNewBar(
          version: '$version',
          width: 420,
          onOpen: () => _navigate(_DesktopView.settings),
        ),
      );
    });
    final c = context.colors;
    // Watch only the derived count (not the whole list) so the shell doesn't
    // rebuild every tick — that's what keeps the per-row provider scoping
    // effective.
    final activeCount = ref.watch(activeStatsProvider.select((s) => s.total));
    final filter = ref.watch(listFilterProvider);
    final paneOpen =
        _view == _DesktopView.active &&
        _selectedId != null &&
        ref.watch(downloadItemProvider(_selectedId!).select((it) => it != null));
    final search = switch (_view) {
      _DesktopView.completed => 'Search ${filter.kind?.label.toLowerCase() ?? 'finished'}',
      _ => 'Search, run a command or paste a link',
    };

    final content = switch (_view) {
      _DesktopView.active =>
        activeCount == 0 && !filter.searching && filter.state == null
            ? SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: EmptyScreen(onAdd: _showAddModal),
              )
            : ActiveScreen(onOpenDetail: _select, selectedId: paneOpen ? _selectedId : null),
      _DesktopView.completed => const CompletedScreen(),
      _DesktopView.settings => const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(title: 'Settings', summary: Text('Saved as you change them')),
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(24, 6, 24, 40),
              child: Align(alignment: Alignment.topLeft, child: SettingsScreen()),
            ),
          ),
        ],
      ),
    };

    return Focus(
      focusNode: _keysFocus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: c.bg0,
        body: Column(
          children: [
            _TopBar(
              search: search,
              searchFocus: _searchFocus,
              onSearchTyped: _onSearchTyped,
              showClipBanner: _showClipBanner,
              onClipBannerTap: () => _showAddModal(fromClipboard: true),
              onAddUrl: _showAddModal,
              commands: _commands,
              onLinks: _addFromBox,
            ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Sidebar(
                    view: _view,
                    filter: filter,
                    onOpenActive: _openActive,
                    onOpenCompleted: _openCompleted,
                    onSettings: () => _navigate(_DesktopView.settings),
                  ),
                  // messages float over the page alone, never over the
                  // sidebar or the status bar
                  Expanded(
                    child: ScaffoldMessenger(
                      key: _pageMessages,
                      child: Scaffold(
                        backgroundColor: c.bg0,
                        body: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(child: content),
                            if (paneOpen)
                              Container(
                                width: _paneW,
                                decoration: BoxDecoration(
                                  border: Border(left: BorderSide(color: c.line)),
                                ),
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(20),
                                  child: DetailScreen(
                                    key: ValueKey(_selectedId),
                                    itemId: _selectedId!,
                                    pane: true,
                                    onBack: () => setState(() => _selectedId = null),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            _StatusBar(
              selectedId: _view == _DesktopView.active ? _selectedId : null,
              onMain: () {
                final it = _selected;
                if (it != null) downloadActions(it, ref).first?.run(context);
              },
              onActions: _openActions,
            ),
          ],
        ),
      ),
    );
  }
}

const _actionsKey = SingleActivator(LogicalKeyboardKey.keyK, control: true);

/// The window's one top bar: the logo, search, Add URL, a copied link on
/// offer, and the window buttons. Its empty parts move the window.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.search,
    required this.searchFocus,
    required this.onSearchTyped,
    required this.showClipBanner,
    required this.onClipBannerTap,
    required this.onAddUrl,
    required this.commands,
    required this.onLinks,
  });

  final String search;
  final FocusNode searchFocus;
  final VoidCallback onSearchTyped;
  final bool showClipBanner;
  final VoidCallback onClipBannerTap;
  final VoidCallback onAddUrl;
  final List<BoxCommand> commands;
  final void Function(String text, int count) onLinks;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      height: 52,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          DragToMoveArea(
            child: Container(
              width: _sidebarW - 14,
              height: 52,
              padding: const EdgeInsets.only(left: 18),
              alignment: Alignment.centerLeft,
              child: const ShinsokuLogo(size: 24),
            ),
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460, minWidth: 180),
              child: _ToolbarSearch(
                placeholder: search,
                focusNode: searchFocus,
                onTyped: onSearchTyped,
                commands: commands,
                onLinks: onLinks,
              ),
            ),
          ),
          const SizedBox(width: 12),
          SBtn(
            kind: BtnKind.primary,
            icon: Icons.add_rounded,
            onPressed: onAddUrl,
            child: const Text('Add URL'),
          ),
          if (showClipBanner) ...[
            const SizedBox(width: 10),
            GestureDetector(
              onTap: onClipBannerTap,
              child: Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: c.accentWash,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.accent.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.content_paste_rounded, size: 14, color: c.accent),
                    const SizedBox(width: 8),
                    Text(
                      'Link copied — download?',
                      style: c.text.uiBase().copyWith(fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const Expanded(child: DragToMoveArea(child: SizedBox(height: 52))),
          const _WindowButtons(),
        ],
      ),
    );
  }
}

class _WindowButtons extends StatefulWidget {
  const _WindowButtons();

  @override
  State<_WindowButtons> createState() => _WindowButtonsState();
}

class _WindowButtonsState extends State<_WindowButtons> with WindowListener {
  bool _maximized = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.isMaximized().then((m) {
      if (mounted) setState(() => _maximized = m);
    });
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() => setState(() => _maximized = true);

  @override
  void onWindowUnmaximize() => setState(() => _maximized = false);

  Future<void> _toggleMaximize() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _WinBtn(
          icon: Icons.remove_rounded,
          label: 'Minimise to the tray',
          onTap: () => TrayService.instance.hideToTray(),
        ),
        _WinBtn(
          icon: _maximized ? Icons.filter_none_rounded : Icons.crop_square_rounded,
          label: _maximized ? 'Restore' : 'Maximise',
          iconSize: _maximized ? 12.5 : 14,
          onTap: _toggleMaximize,
        ),
        _WinBtn(
          icon: Icons.close_rounded,
          label: 'Close',
          danger: true,
          onTap: () => windowManager.close(),
        ),
      ],
    );
  }
}

class _WinBtn extends StatefulWidget {
  const _WinBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
    this.iconSize = 15,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;
  final double iconSize;

  @override
  State<_WinBtn> createState() => _WinBtnState();
}

class _WinBtnState extends State<_WinBtn> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final hoverBg = widget.danger ? const Color(0xFFE13050) : c.bg3;
    return Semantics(
      button: true,
      label: widget.label,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 46,
            height: 52,
            color: _hover ? hoverBg : Colors.transparent,
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: _hover ? (widget.danger ? Colors.white : c.hi) : c.mid,
            ),
          ),
        ),
      ),
    );
  }
}

class _Sidebar extends ConsumerWidget {
  const _Sidebar({
    required this.view,
    required this.filter,
    required this.onOpenActive,
    required this.onOpenCompleted,
    required this.onSettings,
  });

  final _DesktopView view;
  final ListFilter filter;
  final void Function(ActiveState?) onOpenActive;
  final void Function(FileKind?) onOpenCompleted;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    // ints in a record compare by value, so this rebuilds only when a count moves
    final (total, running, waiting, paused, failed) = ref.watch(
      activeStatsProvider.select(
        (s) => (
          s.total,
          s.states[ActiveState.running] ?? 0,
          s.states[ActiveState.waiting] ?? 0,
          s.states[ActiveState.paused] ?? 0,
          s.states[ActiveState.failed] ?? 0,
        ),
      ),
    );
    final states = {
      ActiveState.running: running,
      ActiveState.waiting: waiting,
      ActiveState.paused: paused,
      ActiveState.failed: failed,
    };
    final completed = ref.watch(completedProvider);
    final kinds = countKinds(completed);
    final onActive = view == _DesktopView.active;
    final onCompleted = view == _DesktopView.completed;

    return Container(
      width: _sidebarW,
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: c.line)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _NavItem(
            icon: Icons.bolt_rounded,
            iconColor: c.accent,
            label: 'Downloading',
            count: total,
            active: onActive && filter.state == null,
            onTap: () => onOpenActive(null),
          ),
          _NavItem(
            icon: Icons.check_circle_outline_rounded,
            iconColor: c.mint,
            label: 'Completed',
            count: completed.length,
            active: onCompleted && filter.kind == null,
            onTap: () => onOpenCompleted(null),
          ),
          // scrolls rather than overflows a short window
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (states.values.any((n) => n > 0)) ...[
                    const _SectionLabel('BY STATE'),
                    for (final MapEntry(key: s, value: n) in states.entries)
                      if (n > 0)
                        _NavItem(
                          dot: stateDot(c, s),
                          label: s.label,
                          count: n,
                          active: onActive && filter.state == s,
                          onTap: () => onOpenActive(s),
                        ),
                  ],
                  if (kinds.isNotEmpty) ...[
                    const _SectionLabel('LIBRARY'),
                    for (final MapEntry(key: k, value: n) in kinds.entries)
                      _NavItem(
                        icon: kindIcon(k),
                        label: k.label,
                        count: n,
                        active: onCompleted && filter.kind == k,
                        onTap: () => onOpenCompleted(k),
                      ),
                  ],
                ],
              ),
            ),
          ),
          const _StorageCard(),
          _NavItem(
            icon: Icons.tune_rounded,
            label: 'Settings',
            active: view == _DesktopView.settings,
            onTap: onSettings,
          ),
          const _VersionFooter(),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 18, 10, 6),
    child: Text(text, style: context.colors.text.section()),
  );
}

/// Free space on the drive new downloads go to. Hidden until it is known.
class _StorageCard extends ConsumerWidget {
  const _StorageCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final space = ref.watch(diskSpaceProvider).value;
    if (space == null || space.totalBytes == BigInt.zero) return const SizedBox.shrink();
    final free = space.freeBytes.toInt();
    final total = space.totalBytes.toInt();
    final used = ((total - free) / total).clamp(0.0, 1.0);
    final low = _lowSpace(free, total);
    return Tooltip(
      message: '${fmtBytes(free)} free of ${fmtBytes(total)} on the drive downloads go to',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Storage', style: c.text.uiSm()),
                Text(
                  '${fmtBytes(free)} free',
                  style: c.text.monoSm(color: low ? c.amber : c.mid).copyWith(fontSize: 11),
                ),
              ],
            ),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: used,
                minHeight: 3,
                backgroundColor: c.bg3,
                valueColor: AlwaysStoppedAnimation(low ? c.amber : c.bg4),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Under a gigabyte, or a twentieth of the drive, left.
bool _lowSpace(int free, int total) => free < 1024 * 1024 * 1024 || free < total / 20;

/// The foot of the sidebar: the version running, or where an update stands,
/// down to "Restart to update" once one is ready. Its own ConsumerWidget, so
/// updating doesn't rebuild the sidebar.
class _VersionFooter extends ConsumerWidget {
  const _VersionFooter();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final u = ref.watch(updateProvider);
    final update = ref.read(updateProvider.notifier);
    final prompt = switch (u.stage) {
      UpdateStage.ready => (
        Icons.restart_alt_rounded,
        'Restart to update',
        'v${u.version}',
        update.restartToUpdate,
      ),
      UpdateStage.downloading => (
        Icons.downloading_rounded,
        'Downloading v${u.version}',
        u.progress == null ? '' : fmtPctWhole(u.progress!),
        null,
      ),
      UpdateStage.available when u.version != null => (
        Icons.arrow_circle_up_rounded,
        u.canInstall ? 'Update' : 'Update available',
        'v${u.version}',
        u.canInstall ? update.download : update.openPage,
      ),
      _ => null,
    };
    if (prompt case (final icon, final label, final trailing, final onTap)) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Semantics(
          button: onTap != null,
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: c.accentWash,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.accent.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(icon, size: 16, color: c.accent),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: c.text.uiBase(weight: FontWeight.w500).copyWith(fontSize: 12.5),
                    ),
                  ),
                  Text(trailing, style: c.text.monoSm(color: c.accent)),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final version = ref.watch(appVersionProvider).value;
    if (version == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 10),
      child: Text('v$version', style: c.text.monoSm(color: c.low).copyWith(fontSize: 11)),
    );
  }
}

/// A sidebar line: an icon or a coloured dot, its name and a count. The
/// current one sits on a soft highlight.
class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.label,
    required this.active,
    required this.onTap,
    this.icon,
    this.iconColor,
    this.dot,
    this.count,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;
  final IconData? icon;

  /// The icon's colour while this line is the current one.
  final Color? iconColor;
  final Color? dot;
  final int? count;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final on = widget.active;
    return Semantics(
      button: true,
      selected: on,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 34,
            margin: const EdgeInsets.symmetric(vertical: 1),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: on ? c.bg3 : (_hovered ? c.bg2 : Colors.transparent),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  child: widget.dot != null
                      ? Center(
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(color: widget.dot, shape: BoxShape.circle),
                          ),
                        )
                      : Icon(widget.icon, size: 16, color: on ? (widget.iconColor ?? c.hi) : c.mid),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: c.text.uiBase(
                      color: on ? c.hi : c.soft,
                      weight: on ? FontWeight.w500 : FontWeight.w400,
                    ),
                  ),
                ),
                if (widget.count != null)
                  Text(
                    '${widget.count}',
                    style: c.text.monoSm(color: on ? c.soft : c.low).copyWith(fontSize: 11),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Along the bottom of the window: how the downloads stand, the browser,
/// off-peak hours and free space.
class _StatusBar extends ConsumerWidget {
  const _StatusBar({required this.selectedId, required this.onMain, required this.onActions});

  /// The download Enter and Ctrl K act on, if any.
  final String? selectedId;
  final VoidCallback onMain;
  final VoidCallback onActions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final stats = ref.watch(activeStatsProvider);
    final done = ref.watch(completedProvider.select((l) => l.length));
    final running = stats.states[ActiveState.running] ?? 0;
    final left = stats.total == 0
        ? '$done finished'
        : '${stats.total} download${stats.total == 1 ? '' : 's'}'
              '${running > 0 ? ' · $running running · ${fmtSpeed(stats.speedBps)}' : ''}';
    final toast = ref.watch(barToastProvider);
    final hours = ref.watch(settingsProvider.select((s) => s.offPeakHours));
    final space = ref.watch(diskSpaceProvider).value;
    // only the word, so the bar doesn't rebuild with every tick of a download
    final main = selectedId == null
        ? null
        : ref.watch(
            downloadItemProvider(
              selectedId!,
            ).select((it) => it == null ? null : mainActionLabel(it)),
          );

    Widget item(String text, {Color? color}) => Padding(
      padding: const EdgeInsets.only(left: 18),
      child: Text(text, style: c.text.uiSm(color: color)),
    );

    Widget hint(String label, List<String> keys, VoidCallback onTap, {bool strong = false}) =>
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.only(left: 14),
              child: Row(
                children: [
                  Text(
                    label,
                    style: c.text
                        .uiSm(color: strong ? c.hi : null)
                        .copyWith(fontWeight: strong ? FontWeight.w600 : null),
                  ),
                  const SizedBox(width: 6),
                  KeyCaps(keys),
                ],
              ),
            ),
          ),
        );

    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: toast != null
                ? Row(
                    children: [
                      Icon(Icons.check_rounded, size: 14, color: c.mint),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          toast,
                          style: c.text.uiSm(color: c.hi),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  )
                : Text(left, style: c.text.uiSm(), maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          const _CaptureState(),
          if (hours.days != 0 && hours.startMin != hours.endMin)
            item('Off-peak ${fmtClock(hours.startMin)}–${fmtClock(hours.endMin)}'),
          if (space != null && space.totalBytes > BigInt.zero)
            item(
              '${fmtBytes(space.freeBytes.toInt())} free',
              color: _lowSpace(space.freeBytes.toInt(), space.totalBytes.toInt()) ? c.amber : null,
            ),
          if (main != null) ...[
            Container(width: 1, height: 14, margin: const EdgeInsets.only(left: 16), color: c.line),
            hint(main, keysOf(enterKey), onMain, strong: true),
            hint('Actions', keysOf(_actionsKey), onActions),
          ],
        ],
      ),
    );
  }
}

/// The browser extension's link, while browser integration is on.
class _CaptureState extends ConsumerWidget {
  const _CaptureState();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final cap = ref.watch(captureProvider);
    if (!cap.enabled) return const SizedBox.shrink();
    final status = ref.watch(captureStatusProvider).value;
    final running = (status?.running ?? cap.running) && cap.port != 0;
    final seen = (status?.lastSeenMs ?? 0) > 0;
    final (text, dot) = !running
        ? ('Browser capture stopped', c.danger)
        : seen
        ? ('${cap.paired.isEmpty ? 'Browser' : cap.paired.last.name} connected', c.mint)
        : ('Waiting for your browser', c.amber);
    return Padding(
      padding: const EdgeInsets.only(left: 18),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(text, style: c.text.uiSm()),
        ],
      ),
    );
  }
}

/// The top bar's search box, kept in step with the list filter: a search
/// cleared elsewhere (the no-match note's button) empties it too. It also
/// runs commands, and downloads a link pasted into it: what it offers drops
/// down under it, the arrow keys pick, Enter runs.
class _ToolbarSearch extends ConsumerStatefulWidget {
  const _ToolbarSearch({
    required this.placeholder,
    required this.focusNode,
    required this.onTyped,
    required this.commands,
    required this.onLinks,
  });

  final String placeholder;
  final FocusNode focusNode;
  final VoidCallback onTyped;
  final List<BoxCommand> commands;
  final void Function(String text, int count) onLinks;

  @override
  ConsumerState<_ToolbarSearch> createState() => _ToolbarSearchState();
}

class _ToolbarSearchState extends ConsumerState<_ToolbarSearch> {
  late final TextEditingController _ctrl;
  final _link = LayerLink();
  final _drop = OverlayPortalController();
  List<BoxCommand> _offers = const [];
  int _at = 0;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: ref.read(listFilterProvider).search);
    widget.focusNode.addListener(_update);
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_update);
    _ctrl.dispose();
    super.dispose();
  }

  bool get _holdsLink => linkTokens(_ctrl.text).isNotEmpty;

  /// Works out what to offer for the text, and shows or hides it.
  void _update() {
    if (!mounted) return;
    final offers = widget.focusNode.hasFocus
        ? boxSuggestions(_ctrl.text, widget.commands, onLinks: widget.onLinks)
        : const <BoxCommand>[];
    setState(() {
      _offers = offers;
      _at = 0;
    });
    if (offers.isEmpty) {
      _drop.hide();
    } else {
      _drop.show();
    }
  }

  void _run(BoxCommand c) {
    _ctrl.clear();
    ref.read(listFilterProvider.notifier).clearSearch();
    widget.focusNode.unfocus();
    _update();
    c.run();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (_offers.isEmpty || (e is! KeyDownEvent && e is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        setState(() => _at = (_at + 1) % _offers.length);
      case LogicalKeyboardKey.arrowUp:
        setState(() => _at = (_at - 1 + _offers.length) % _offers.length);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        _run(_offers[_at.clamp(0, _offers.length - 1)]);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(listFilterProvider.select((f) => f.search), (_, next) {
      // a link here was never the search
      if (_ctrl.text != next && !_holdsLink) _ctrl.text = next;
    });
    return LayoutBuilder(
      builder: (context, box) => OverlayPortal(
        controller: _drop,
        overlayChildBuilder: (_) => CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomLeft,
          offset: const Offset(0, 6),
          child: Align(
            alignment: Alignment.topLeft,
            // a click on it isn't a click away from the box
            child: TextFieldTapRegion(
              child: _Offers(
                width: box.maxWidth,
                offers: _offers,
                at: _at,
                onHover: (i) => setState(() => _at = i),
                onPick: _run,
              ),
            ),
          ),
        ),
        child: CompositedTransformTarget(
          link: _link,
          child: Focus(
            onKeyEvent: _onKey,
            skipTraversal: true,
            canRequestFocus: false,
            child: SSearchInput(
              width: double.infinity,
              controller: _ctrl,
              focusNode: widget.focusNode,
              placeholder: widget.placeholder,
              shortcut: 'Ctrl F',
              onChanged: (text) {
                // a link is to download, not to look for in the list
                ref.read(listFilterProvider.notifier).setSearch(_holdsLink ? '' : text);
                widget.onTyped();
                _update();
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// What the search box offers, under it: the one Enter runs is marked.
class _Offers extends StatelessWidget {
  const _Offers({
    required this.width,
    required this.offers,
    required this.at,
    required this.onHover,
    required this.onPick,
  });

  final double width;
  final List<BoxCommand> offers;
  final int at;
  final ValueChanged<int> onHover;
  final ValueChanged<BoxCommand> onPick;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: width,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: c.bg2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.lineHi),
          boxShadow: const [
            BoxShadow(color: Color(0x80000000), blurRadius: 32, offset: Offset(0, 12)),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, o) in offers.indexed)
              MouseRegion(
                onEnter: (_) => onHover(i),
                child: GestureDetector(
                  onTap: () => onPick(o),
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: i == at ? c.bg3 : null,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Text(o.label, style: c.text.uiBase()),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            o.note,
                            style: c.text.uiSm(color: c.low),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (i == at) KeyCaps(keysOf(enterKey)),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
