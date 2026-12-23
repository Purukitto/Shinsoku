import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show AnyhowException;
import 'package:material_ui/material_ui.dart';
import '../../models/browser.dart';
import '../../models/format.dart';
import '../../models/links.dart';
import '../../platform.dart';
import '../../providers/browser_provider.dart';
import '../../providers/downloads_provider.dart';
import '../../providers/list_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/version_provider.dart';
import '../../services/link_service.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../browser/browser_screen.dart';
import '../desktop/modals/add_many_modal.dart';
import '../desktop/modals/add_modal.dart';
import '../desktop/screens/completed_screen.dart';
import '../desktop/screens/detail_screen.dart';
import '../desktop/screens/empty_screen.dart';
import '../desktop/screens/settings_screen.dart';
import '../widgets/list_tools.dart';
import '../widgets/messages.dart';
import '../widgets/logo.dart';
import '../widgets/s_btn.dart';
import '../widgets/segmented_control.dart';
import '../widgets/whats_new_bar.dart';
import 'mobile_download_row.dart';

enum _Tab { downloading, completed, browser, settings }

/// The built-in browser is Android's; other phones' builds don't have one.
bool get _hasBrowser => isAndroid;

/// The phone layout: one screen at a time, tabs along the bottom, and each
/// download's page pushed on top so the system back gesture returns.
class MobileShell extends ConsumerStatefulWidget {
  const MobileShell({super.key});

  @override
  ConsumerState<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends ConsumerState<MobileShell> with WidgetsBindingObserver {
  _Tab _tab = _Tab.downloading;

  /// A copied link on offer, until it is taken or dismissed.
  String? _clipLink;

  /// The clip last looked at, so each one is read and offered once.
  int? _clipStamp;

  /// The header holds the search field instead of the logo.
  bool _searching = false;
  late final TextEditingController _search;

  StreamSubscription<BrowserDownload>? _caught;
  StreamSubscription<void>? _showBrowser;

  @override
  void initState() {
    super.initState();
    _search = TextEditingController(text: ref.read(listFilterProvider).search);
    WidgetsBinding.instance.addObserver(this);
    LinkService.listen(_onShared);
    _checkClipboard();
    if (_hasBrowser) {
      final browser = ref.read(browserProvider.notifier);
      _caught = browser.downloads.listen(_onCaught);
      _showBrowser = browser.shows.listen((_) {
        if (mounted) setState(() => _tab = _Tab.browser);
      });
    }
  }

  @override
  void dispose() {
    _caught?.cancel();
    _showBrowser?.cancel();
    LinkService.stop();
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  // Android lets only the app in front read the clipboard, and has no event for
  // a new clip, so it is checked each time Shinsoku comes back to the front.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkClipboard();
  }

  Future<void> _checkClipboard() async {
    if (!ref.read(settingsProvider).clipboardMonitor) return;
    final clip = await LinkService.clip();
    if (clip == null || clip.stamp == _clipStamp) return;
    _clipStamp = clip.stamp;
    String? link;
    if (clip.text && !clip.noLink) {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
      if (isLink(text)) link = text;
    }
    if (mounted) setState(() => _clipLink = link);
  }

  void _onShared(String text) {
    if (!mounted) return;
    if (scanLinks(text).links.length > 1) {
      setState(() => _tab = _Tab.downloading);
      _showAddMany(text: text);
      return;
    }
    final link = findLink(text);
    if (link == null) {
      return say(context, 'No link in what was shared');
    }
    setState(() => _tab = _Tab.downloading);
    _showAdd(url: link);
  }

  /// A download the browser caught: to the download waiting for a new link,
  /// or one whose link expired, else to the Add dialog.
  Future<void> _onCaught(BrowserDownload d) async {
    if (!canFetch(d.url)) {
      return _say('That file exists only inside the page, so Shinsoku can’t download it');
    }
    final downloads = ref.read(downloadsProvider.notifier);
    if (d.urls.isNotEmpty) {
      await downloads.addMany(
        urls: d.urls,
        connections: ref.read(settingsProvider).maxConnections,
        headers: d.headers,
      );
      _say(d.urls.length == 1 ? 'Downloading 1 file' : 'Downloading ${d.urls.length} files');
      return;
    }
    final browser = ref.read(browserProvider.notifier);
    final waiting = ref.read(browserProvider).relinking;
    try {
      final id = await downloads.takeBrowserLink(
        url: d.url,
        filename: d.name,
        headers: d.headers,
        stream: d.stream,
      );
      if (id != null) {
        browser.relinked(id);
        final name = ref.read(downloadItemProvider(id))?.name ?? d.name ?? 'the download';
        _say('Carrying on $name with the new link');
        return;
      }
    } on AnyhowException catch (e) {
      if (waiting != null) browser.relinked(waiting.id, error: e.message);
      return;
    }
    if (!mounted) return;
    _showAdd(url: d.url, headers: d.headers, name: d.name, stay: true);
  }

  void _say(String text) {
    if (mounted) say(context, text);
  }

  void _closeSearch() {
    _search.clear();
    ref.read(listFilterProvider.notifier).clearSearch();
    setState(() => _searching = false);
  }

  void _openDetail(String id) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _DetailPage(id: id)));

  /// The Add dialog. From the browser ([stay]), with the [headers] and [name]
  /// the page gave, and the browser stays in front once it starts.
  void _showAdd({
    String? url,
    bool fromClipboard = false,
    List<(String, String)> headers = const [],
    String? name,
    bool stay = false,
  }) {
    final downloads = ref.read(downloadsProvider.notifier);
    if (url != null && url == _clipLink) setState(() => _clipLink = null);
    void started(String what) {
      if (stay) {
        _say('Downloading $what');
      } else {
        setState(() => _tab = _Tab.downloading);
      }
    }

    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.66),
      builder: (_) => AddDownloadModal(
        initialUrl: url,
        initialHeaders: headers,
        initialName: name,
        fromClipboard: fromClipboard,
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
              downloads.add(
                url: url,
                connections: connections,
                headers: headers,
                expectedChecksum: expectedChecksum,
                scheduled: scheduled,
                saveAs: saveAs,
              );
              started(saveAs.filename ?? name ?? 'it');
            },
        onStartStream:
            ({required url, required headers, title, required scheduled, required saveAs}) {
              downloads.addStream(
                url: url,
                headers: headers,
                title: title,
                scheduled: scheduled,
                saveAs: saveAs,
              );
              started(saveAs.filename ?? title ?? 'the stream');
            },
      ),
    );
  }

  void _showAddMany({String text = ''}) {
    final downloads = ref.read(downloadsProvider.notifier);
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.66),
      builder: (_) => AddManyModal(
        initialText: text,
        onStart:
            ({required urls, required connections, required headers, required scheduled, folder}) {
              downloads.addMany(
                urls: urls,
                connections: connections,
                headers: headers,
                scheduled: scheduled,
                folder: folder,
              );
              setState(() => _tab = _Tab.downloading);
            },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // Only the count, so the shell doesn't rebuild on every progress tick.
    final activeCount = ref.watch(activeStatsProvider.select((s) => s.total));
    ref.listen(settingsProvider.select((s) => s.clipboardMonitor), (_, on) {
      if (on) {
        _clipStamp = null; // look again at what is there now
        _checkClipboard();
      } else {
        setState(() => _clipLink = null);
      }
    });
    ref.listen(listFilterProvider.select((f) => f.search), (_, next) {
      if (_search.text != next) _search.text = next;
    });
    ref.listen(updateProvider.select((u) => u.justUpdated), (_, just) {
      if (!just) return;
      final version = ref.read(updateProvider).newIn;
      ref.read(updateProvider.notifier).ackJustUpdated();
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        whatsNewBar(version: '$version', onOpen: () => setState(() => _tab = _Tab.settings)),
      );
    });
    final clipLink = _clipLink;
    final browsing = _tab == _Tab.browser;
    final searching = _searching && _tab != _Tab.settings && !browsing;
    // a link typed or pasted into the search box, offered for download
    final typed = searching ? ref.watch(listFilterProvider.select((f) => f.search.trim())) : '';
    final found = linkTokens(typed).isEmpty ? LinkScan.empty : scanLinks(typed);

    return PopScope(
      // back closes the search before it leaves the app
      canPop: !searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeSearch();
      },
      child: _scaffold(c, activeCount, clipLink, searching, typed, found.links),
    );
  }

  Widget _scaffold(
    SColors c,
    int activeCount,
    String? clipLink,
    bool searching,
    String typed,
    List<String> typedLinks,
  ) {
    final browsing = _tab == _Tab.browser;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          (Theme.of(context).brightness == Brightness.dark
                  ? SystemUiOverlayStyle.light
                  : SystemUiOverlayStyle.dark)
              .copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
        backgroundColor: c.bg0,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              // the browser has its own address bar
              if (!browsing)
                _Header(
                  search: searching ? _search : null,
                  canSearch: _tab != _Tab.settings,
                  onSearch: () => setState(() => _searching = true),
                  onCloseSearch: _closeSearch,
                  onChanged: ref.read(listFilterProvider.notifier).setSearch,
                ),
              if (typedLinks.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _ClipOffer(
                    title: typedLinks.length == 1
                        ? 'Download this link'
                        : 'Download ${typedLinks.length} files',
                    icon: Icons.link_rounded,
                    link: typedLinks.first,
                    onOpen: () {
                      _closeSearch();
                      setState(() => _tab = _Tab.downloading);
                      if (typedLinks.length == 1) {
                        _showAdd(url: typedLinks.first);
                      } else {
                        _showAddMany(text: typed);
                      }
                    },
                    onDismiss: _closeSearch,
                  ),
                ),
              if (_tab == _Tab.downloading && clipLink != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _ClipOffer(
                    link: clipLink,
                    onOpen: () => _showAdd(url: clipLink, fromClipboard: true),
                    onDismiss: () => setState(() => _clipLink = null),
                  ),
                ),
              Expanded(
                child: switch (_tab) {
                  _Tab.downloading =>
                    activeCount == 0 &&
                            !ref.watch(
                              listFilterProvider.select((f) => f.searching || f.state != null),
                            )
                        ? SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: EmptyScreen(onAdd: _showAdd),
                          )
                        : _DownloadingList(onOpen: _openDetail),
                  _Tab.completed => const CompletedScreen(),
                  _Tab.browser => BrowserScreen(
                    onLeave: () => setState(() => _tab = _Tab.downloading),
                  ),
                  _Tab.settings => const Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PageHeader(title: 'Settings', compact: true),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(16, 4, 16, 32),
                          child: SettingsScreen(),
                        ),
                      ),
                    ],
                  ),
                },
              ),
            ],
          ),
        ),
        floatingActionButton: _tab == _Tab.downloading && activeCount > 0
            ? _AddButton(onTap: _showAdd)
            : null,
        // the browser's own bar goes with the tabs, so messages float above both
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (browsing) const BrowserToolBar(),
            _BottomNav(tab: _tab, onSelect: (t) => setState(() => _tab = t)),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.search,
    required this.canSearch,
    required this.onSearch,
    required this.onCloseSearch,
    required this.onChanged,
  });

  /// The search field's text while searching; null shows the logo.
  final TextEditingController? search;

  /// Whether this tab has a list to search.
  final bool canSearch;
  final VoidCallback onSearch;
  final VoidCallback onCloseSearch;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final search = this.search;
    return Container(
      height: 56,
      padding: const EdgeInsets.only(left: 16, right: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: search != null
            ? [
                Expanded(
                  child: SSearchInput(
                    width: double.infinity,
                    controller: search,
                    autofocus: true,
                    placeholder: 'Search',
                    onChanged: onChanged,
                  ),
                ),
                const SizedBox(width: 2),
                SIconBtn(
                  icon: Icons.arrow_back_rounded,
                  size: 44,
                  tooltip: 'Close search',
                  onPressed: onCloseSearch,
                ),
              ]
            : [
                const ShinsokuLogo(size: 26),
                const SizedBox(width: 12),
                const Expanded(
                  child: Align(alignment: Alignment.centerRight, child: _UpdateChip()),
                ),
                if (canSearch) ...[
                  const SizedBox(width: 4),
                  SIconBtn(
                    icon: Icons.search_rounded,
                    size: 44,
                    tooltip: 'Search',
                    onPressed: onSearch,
                  ),
                ],
              ],
      ),
    );
  }
}

/// The phone's counterpart of the sidebar's update line: nothing until a newer
/// release is found, then a chip that fetches it, shows how far it has got,
/// and opens Android's installer once it's here. Its own ConsumerWidget so
/// updating doesn't rebuild the header.
class _UpdateChip extends ConsumerWidget {
  const _UpdateChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final u = ref.watch(updateProvider);
    final update = ref.read(updateProvider.notifier);
    final v = u.version;
    if (v == null) return const SizedBox.shrink();
    final (label, trailing, semantics, onTap) = switch (u.stage) {
      UpdateStage.ready => ('Install', 'v$v', 'Install version $v', update.install),
      UpdateStage.downloading => (
        'Update',
        u.progress == null ? 'v$v' : fmtPctWhole(u.progress!),
        'Downloading version $v',
        null,
      ),
      _ => (
        'Update',
        'v$v',
        'Update available, version $v',
        u.canInstall ? update.download : update.openPage,
      ),
    };
    return Semantics(
      button: onTap != null,
      label: semantics,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: c.accentWash,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: c.accent.withValues(alpha: 0.3)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                u.stage == UpdateStage.ready
                    ? Icons.install_mobile_rounded
                    : Icons.arrow_circle_up_rounded,
                size: 16,
                color: c.accent,
              ),
              const SizedBox(width: 7),
              // gives way first on a narrow screen or with large text
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: c.text.uiSm().copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  trailing,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: c.text.monoSm(color: c.accent),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The phone's take on the desktop toolbar's "Link copied" banner: the copied
/// link, opening the Add dialog with it, or dismissed until the next copy.
class _ClipOffer extends StatelessWidget {
  const _ClipOffer({
    required this.link,
    required this.onOpen,
    required this.onDismiss,
    this.title = 'Link copied — download?',
    this.icon = Icons.content_paste_rounded,
  });

  final String link;
  final String title;
  final IconData icon;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.accentWash,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.accent.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              child: GestureDetector(
                onTap: onOpen,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 11, 4, 11),
                  child: Row(
                    children: [
                      Icon(icon, size: 18, color: c.accent),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: c.text.uiBase(weight: FontWeight.w500)),
                            const SizedBox(height: 3),
                            Text(
                              link,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: c.text.monoSm(color: c.mid),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Semantics(
            button: true,
            label: 'Dismiss',
            child: GestureDetector(
              onTap: onDismiss,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Icon(Icons.close_rounded, size: 18, color: c.low),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DownloadingList extends ConsumerWidget {
  const _DownloadingList({required this.onOpen});

  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Structural changes only; each row watches its own item.
    final ids = ref.watch(visibleDownloadIdsProvider);
    final lines = linesOf(ids, ref.watch(activeSectionsProvider));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ActivePageHeader(shown: ids.length, compact: true),
        const StateChips(),
        const RepaintBoundary(child: ThroughputStrip(compact: true)),
        Expanded(
          child: ids.isEmpty
              ? const SingleChildScrollView(child: NoMatches())
              : ListView.builder(
                  // bottom room for the add button
                  padding: const EdgeInsets.only(bottom: 96),
                  itemCount: lines.length,
                  itemBuilder: (context, i) {
                    final line = lines[i];
                    if (line.head case final head?) return SectionHead(head, compact: true);
                    final id = line.id!;
                    return RepaintBoundary(
                      child: MobileDownloadRow(key: ValueKey(id), id: id, onOpen: () => onOpen(id)),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _DetailPage extends StatelessWidget {
  const _DetailPage({required this.id});

  final String id;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg0,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          child: DetailScreen(itemId: id, onBack: () => Navigator.of(context).pop()),
        ),
      ),
    );
  }
}

class _AddButton extends StatelessWidget {
  const _AddButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: 'Add a download',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            gradient: c.accentGradient,
            borderRadius: BorderRadius.circular(16),
            // lifted off the list, without a coloured glow
            boxShadow: const [
              BoxShadow(color: Color(0x73000000), blurRadius: 16, offset: Offset(0, 6)),
            ],
          ),
          child: Icon(Icons.add_rounded, size: 26, color: c.accentInk),
        ),
      ),
    );
  }
}

/// The tabs: Downloading, Completed, Browser (Android) and Settings. The
/// current one sits on a soft pill behind its icon.
class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.tab, required this.onSelect});

  final _Tab tab;
  final ValueChanged<_Tab> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.bg1,
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 68,
          child: Row(
            children: [
              _item(c, _Tab.downloading, Icons.bolt_rounded, 'Downloading', c.accent),
              _item(c, _Tab.completed, Icons.check_circle_outline_rounded, 'Completed', c.mint),
              if (_hasBrowser) _item(c, _Tab.browser, Icons.public_rounded, 'Browser', c.hi),
              _item(c, _Tab.settings, Icons.tune_rounded, 'Settings', c.hi),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(SColors c, _Tab t, IconData icon, String label, Color tint) {
    final on = tab == t;
    return Expanded(
      child: Semantics(
        selected: on,
        button: true,
        child: GestureDetector(
          onTap: () => onSelect(t),
          behavior: HitTestBehavior.opaque,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: 56,
                height: 30,
                decoration: BoxDecoration(
                  color: on ? c.bg3 : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Icon(icon, size: 20, color: on ? tint : c.mid),
              ),
              const SizedBox(height: 4),
              // on one line whatever the text size: the icon says it too
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.3,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: c.text
                          .uiSm(color: on ? c.hi : c.mid)
                          .copyWith(fontWeight: on ? FontWeight.w600 : FontWeight.w400),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
