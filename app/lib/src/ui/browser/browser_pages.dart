import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../models/format.dart';
import '../../providers/browser_provider.dart';
import '../../services/browser_service.dart';
import '../../services/storage_service.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/action_sheet.dart';
import '../widgets/list_tools.dart';
import '../widgets/messages.dart';
import '../widgets/s_btn.dart';
import '../widgets/s_menu.dart';
import '../widgets/s_toggle.dart';
import '../widgets/segmented_control.dart';
import '../widgets/settings_parts.dart';
import 'form_field.dart';
import 'start_page.dart';

// ── sheets ────────────────────────────────────────────────────────────────

/// The open tabs: switch, close, or open another.
Future<void> showTabsSheet(BuildContext context, WidgetRef ref) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: context.colors.bg1,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => Consumer(
    builder: (sheet, ref, _) {
      final c = sheet.colors;
      final s = ref.watch(browserProvider.select((s) => (s.tabs, s.current)));
      final b = ref.read(browserProvider.notifier);
      final (tabs, current) = s;
      final private = tabs.where((t) => t.incognito).length;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
                child: Row(
                  children: [
                    Text('Tabs', style: c.text.head(size: 17)),
                    const SizedBox(width: 8),
                    Text('${tabs.length}', style: c.text.monoSm(color: c.low)),
                    const Spacer(),
                    Builder(
                      builder: (anchor) => SIconBtn(
                        icon: Icons.more_horiz_rounded,
                        size: 44,
                        tooltip: 'More',
                        onPressed: () async {
                          final pick = await showSMenu<String>(anchor, [
                            if (private > 0)
                              const SMenuItem(
                                'private',
                                'Close private tabs',
                                icon: Icons.visibility_off_outlined,
                              ),
                            SMenuItem(
                              'all',
                              'Close all tabs',
                              icon: Icons.close_rounded,
                              color: c.danger,
                            ),
                          ]);
                          if (pick == null) return;
                          final n = pick == 'private' ? private : tabs.length;
                          final closed = await b.closeAll(privateOnly: pick == 'private');
                          if (sheet.mounted) Navigator.pop(sheet);
                          if (!context.mounted) return;
                          final kind = pick == 'private' ? 'private tab' : 'tab';
                          say(
                            context,
                            n == 1 ? 'Closed 1 $kind' : 'Closed $n ${kind}s',
                            undo: closed.isEmpty ? null : () => b.reopen(closed),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final t in tabs)
                      InkWell(
                        onTap: () {
                          b.select(t.id);
                          Navigator.pop(sheet);
                        },
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 60),
                          padding: const EdgeInsets.fromLTRB(18, 6, 6, 6),
                          decoration: BoxDecoration(
                            color: t.id == current ? c.selected : null,
                            border: Border(
                              top: BorderSide(color: c.line),
                              left: BorderSide(
                                color: t.id == current ? c.accent : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                t.incognito ? Icons.visibility_off_outlined : Icons.public_rounded,
                                size: 18,
                                color: c.mid,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      t.url.isEmpty
                                          ? (t.incognito ? 'Private tab' : 'New tab')
                                          : t.shownTitle,
                                      style: c.text.uiBase(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    if (t.url.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        hostOf(t.url),
                                        style: c.text.uiSm(color: c.low),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              SIconBtn(
                                icon: Icons.close_rounded,
                                size: 44,
                                tooltip: 'Close tab',
                                onPressed: () => b.closeTab(t.id),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.line)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SBtn(
                        icon: Icons.visibility_off_outlined,
                        onPressed: () {
                          b.newTab(incognito: true);
                          Navigator.pop(sheet);
                        },
                        child: const Text('Private tab'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SBtn(
                        kind: BtnKind.solid,
                        icon: Icons.add_rounded,
                        onPressed: () {
                          b.newTab();
                          Navigator.pop(sheet);
                        },
                        child: const Text('New tab'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  ),
);

/// The browser's menu.
Future<void> showBrowserMenu(BuildContext context, WidgetRef ref) async {
  final s = ref.read(browserProvider);
  final b = ref.read(browserProvider.notifier);
  final tab = s.tab;
  final url = tab?.url ?? '';
  final page = url.startsWith('http');
  final allowed = page && s.siteAllowed(url);
  final marked = page && s.isBookmarked(url);
  final picked = await showActionSheet<String>(
    context,
    title: page ? url : null,
    tiles: [
      if (page) ...[
        SheetItem(
          'bookmark',
          marked ? 'Bookmarked' : 'Bookmark',
          icon: marked ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
          checked: marked,
        ),
        const SheetItem('find', 'Find', icon: Icons.search_rounded),
        const SheetItem('copy', 'Copy link', icon: Icons.content_copy_rounded),
        const SheetItem('translate', 'Translate', icon: Icons.translate_rounded),
      ],
    ],
    items: [
      const SheetItem('new', 'New tab', icon: Icons.add_box_outlined),
      const SheetItem('private', 'New private tab', icon: Icons.visibility_off_outlined),
      null,
      if (page) ...[
        SheetItem('desktop', 'Desktop site', icon: Icons.computer_rounded, checked: tab!.desktop),
        const SheetItem('hide', 'Hide an element', icon: Icons.ads_click_rounded),
        if (s.blocking)
          SheetItem(
            'site',
            allowed ? 'Block on this site again' : 'Don’t block on this site',
            icon: allowed ? Icons.shield_outlined : Icons.remove_moderator_outlined,
            trailing: allowed ? null : '${tab.blocked} blocked',
          ),
        null,
      ],
      const SheetItem('bookmarks', 'Bookmarks', icon: Icons.bookmarks_outlined),
      const SheetItem('history', 'History', icon: Icons.history_rounded),
      const SheetItem('settings', 'Browser settings', icon: Icons.tune_rounded),
    ],
  );
  if (!context.mounted) return;
  switch (picked) {
    case 'new':
      b.newTab();
    case 'private':
      b.newTab(incognito: true);
    case 'bookmark':
      final on = b.toggleBookmark();
      say(context, on ? 'Bookmarked' : 'Bookmark removed', undo: on ? null : b.toggleBookmark);
    case 'find':
      b.startFind();
    case 'desktop':
      b.setDesktop(!tab!.desktop);
    case 'translate':
      b.translate();
    case 'hide':
      b.startPicking();
    case 'site':
      b.toggleSite(url);
    case 'copy':
      await _copyLink(context, url);
    case 'bookmarks':
      await _push(context, const BookmarksPage());
    case 'history':
      await _push(context, const HistoryPage());
    case 'settings':
      await _push(context, const BrowserSettingsPage());
  }
}

Future<void> _copyLink(BuildContext context, String url) async {
  await Clipboard.setData(ClipboardData(text: url));
  if (context.mounted) say(context, 'Link copied');
}

Future<void> _push(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

// ── pages ─────────────────────────────────────────────────────────────────

/// A page of its own over the browser: a back button, the page's header, and
/// what it lists.
class SubPage extends StatelessWidget {
  const SubPage({
    super.key,
    required this.title,
    this.count,
    this.summary,
    this.actions = const [],
    required this.child,
  });

  final String title;
  final String? count;
  final String? summary;
  final List<Widget> actions;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      backgroundColor: c.bg0,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 56,
              padding: const EdgeInsets.only(left: 6, right: 6),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.line)),
              ),
              child: Row(
                children: [
                  SIconBtn(
                    icon: Icons.arrow_back_rounded,
                    size: 44,
                    tooltip: 'Back',
                    // maybe: a page with something unsaved asks first
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
            PageHeader(title: title, count: count, compact: true, actions: actions),
            // the page's width, and all of it: it may say how to use the page
            if (summary != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text(summary!, style: c.text.uiBase(color: c.mid).copyWith(fontSize: 13)),
              ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

class HistoryPage extends ConsumerWidget {
  const HistoryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(browserProvider.select((s) => s.history));
    final b = ref.read(browserProvider.notifier);
    return SubPage(
      title: 'History',
      count: '${history.length}',
      summary: history.isEmpty ? null : 'Private tabs leave nothing here',
      actions: [
        if (history.isNotEmpty)
          SBtn(
            size: BtnSize.sm,
            onPressed: () => showClearDataSheet(context, ref),
            child: const Text('Clear'),
          ),
      ],
      child: history.isEmpty
          ? const EmptyNote(
              icon: Icons.history_rounded,
              title: 'No history yet',
              text: 'Pages you open are listed here, except in private tabs.',
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 24),
              itemCount: history.length,
              itemBuilder: (_, i) {
                final v = history[i];
                return PageLine(
                  title: v.title,
                  url: v.url,
                  trailing: timeAgo(v.at),
                  onTap: () {
                    b.open(v.url);
                    Navigator.of(context).pop();
                  },
                  onMore: () async {
                    final pick = await showActionSheet<String>(
                      context,
                      title: v.url,
                      items: [
                        const SheetItem('tab', 'Open in a new tab', icon: Icons.add_box_outlined),
                        const SheetItem('copy', 'Copy link', icon: Icons.content_copy_rounded),
                        SheetItem(
                          'remove',
                          'Remove from history',
                          icon: Icons.close_rounded,
                          danger: true,
                        ),
                      ],
                    );
                    switch (pick) {
                      case 'tab':
                        b.newTab(url: v.url);
                        if (context.mounted) Navigator.of(context).pop();
                      case 'copy':
                        if (context.mounted) await _copyLink(context, v.url);
                      case 'remove':
                        b.removeVisit(v);
                    }
                  },
                );
              },
            ),
    );
  }
}

class BookmarksPage extends ConsumerWidget {
  const BookmarksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final marks = ref.watch(browserProvider.select((s) => s.bookmarks));
    final b = ref.read(browserProvider.notifier);
    return SubPage(
      title: 'Bookmarks',
      count: '${marks.length}',
      child: marks.isEmpty
          ? const EmptyNote(
              icon: Icons.bookmark_border_rounded,
              title: 'No bookmarks yet',
              text: 'Open a page, then tap Bookmark in the browser’s menu.',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 24),
              children: [
                for (final m in marks)
                  PageLine(
                    title: m.title,
                    url: m.url,
                    onTap: () {
                      b.open(m.url);
                      Navigator.of(context).pop();
                    },
                    onMore: () async {
                      final pick = await showActionSheet<String>(
                        context,
                        title: m.url,
                        items: [
                          const SheetItem('tab', 'Open in a new tab', icon: Icons.add_box_outlined),
                          const SheetItem('copy', 'Copy link', icon: Icons.content_copy_rounded),
                          const SheetItem(
                            'remove',
                            'Remove bookmark',
                            icon: Icons.close_rounded,
                            danger: true,
                          ),
                        ],
                      );
                      switch (pick) {
                        case 'tab':
                          b.newTab(url: m.url);
                          if (context.mounted) Navigator.of(context).pop();
                        case 'copy':
                          if (context.mounted) await _copyLink(context, m.url);
                        case 'remove':
                          b.removeBookmark(m.url);
                          if (context.mounted) {
                            say(context, 'Bookmark removed', undo: () => b.restoreBookmarks(marks));
                          }
                      }
                    },
                  ),
              ],
            ),
    );
  }
}

/// Clear browsing data: what to clear, ticked.
Future<void> showClearDataSheet(BuildContext context, WidgetRef ref) async {
  var history = true, cookies = false, storage = false, cache = true;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: context.colors.bg1,
    showDragHandle: true,
    builder: (sheet) => StatefulBuilder(
      builder: (sheet, set) {
        final c = sheet.colors;
        Widget tick(String label, String desc, bool on, void Function(bool) change) => SettingsRow(
          label,
          desc: desc,
          child: SToggle(value: on, onChanged: (v) => set(() => change(v))),
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Clear browsing data', style: c.text.head(size: 17)),
                const SizedBox(height: 6),
                tick('History', 'The pages kept in History.', history, (v) => history = v),
                tick('Cookies', 'Signs you out of sites.', cookies, (v) => cookies = v),
                tick('Site data', 'What sites keep on the phone.', storage, (v) => storage = v),
                tick(
                  'Cache',
                  'Copies of pages and images, kept to load faster.',
                  cache,
                  (v) => cache = v,
                ),
                const SizedBox(height: 12),
                SBtn(
                  kind: BtnKind.danger,
                  disabled: !(history || cookies || storage || cache),
                  onPressed: () => Navigator.pop(sheet, true),
                  child: const Text('Clear'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
  if (ok != true) return;
  await ref
      .read(browserProvider.notifier)
      .clearData(history: history, cookies: cookies, storage: storage, cache: cache);
  if (!context.mounted) return;
  final what = [
    if (history) 'history',
    if (cookies) 'cookies',
    if (storage) 'site data',
    if (cache) 'cache',
  ];
  final last = what.removeLast();
  say(context, 'Cleared ${what.isEmpty ? last : '${what.join(', ')} and $last'}');
}

// ── settings ──────────────────────────────────────────────────────────────

class BrowserSettingsPage extends ConsumerWidget {
  const BrowserSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final s = ref.watch(browserProvider);
    final b = ref.read(browserProvider.notifier);
    final fetched = s.lists.where((l) => l.on && l.fetched > 0).map((l) => l.fetched);
    final newest = fetched.isEmpty ? null : fetched.reduce((a, b) => a > b ? a : b);
    final failed = s.lists.where((l) => l.on && l.error != null).length;
    final hidden = s.hiding.values.fold(0, (n, l) => n + l.length);
    return SubPage(
      title: 'Browser settings',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          SettingsCard(
            icon: Icons.shield_outlined,
            title: 'Blocking',
            children: [
              SettingsRow(
                'Block ads and trackers',
                first: true,
                desc: !s.blocking
                    ? 'Pages load everything they ask for.'
                    : s.updatingLists
                    ? 'Fetching the filter lists…'
                    : s.ruleCount == 0
                    ? 'No filter list fetched yet.'
                    : '${fmtCount(s.ruleCount)} rules'
                          '${newest == null ? '' : ', lists fetched ${timeAgo(DateTime.fromMillisecondsSinceEpoch(newest))}'}',
                child: SToggle(value: s.blocking, onChanged: b.setBlocking),
              ),
              SettingsRow(
                'Block pop-ups',
                desc: 'Windows a page opens without a tap. A blocked one can still be opened.',
                child: SToggle(value: s.popups, onChanged: b.setPopups),
              ),
              _LinkRow(
                'Filter lists',
                desc: failed > 0
                    ? '$failed couldn’t be fetched'
                    : '${s.lists.where((l) => l.on).length} of ${s.lists.length} on',
                warn: failed > 0,
                onTap: () => _push(context, const FilterListsPage()),
              ),
              _LinkRow(
                'Sites nothing is blocked on',
                desc: s.allowedSites.isEmpty ? 'None' : '${s.allowedSites.length}',
                onTap: () => _push(context, const AllowedSitesPage()),
              ),
              _LinkRow(
                'Hidden elements',
                desc: hidden == 0 ? 'Hide one from the menu on a page' : '$hidden',
                onTap: () => _push(context, const HiddenElementsPage()),
              ),
              _LinkRow(
                'Your own rules',
                desc: s.userRules.trim().isEmpty
                    ? 'Rules in the filter list format'
                    : '${s.userRules.trim().split('\n').length} lines',
                onTap: () => _push(context, const OwnRulesPage()),
              ),
            ],
          ),
          SettingsCard(
            icon: Icons.lock_outline_rounded,
            title: 'Privacy',
            children: [
              const _DnsRow(),
              _LinkRow(
                'Clear browsing data',
                first: false,
                desc: 'History, cookies, site data and the cache',
                onTap: () => showClearDataSheet(context, ref),
              ),
            ],
          ),
          SettingsCard(
            icon: Icons.key_rounded,
            title: 'Passwords',
            children: [
              SettingsRow(
                'Offer to save passwords',
                first: true,
                desc: 'Kept on this phone, encrypted. Shinsoku fills them only when you tap Fill.',
                child: SToggle(value: s.savePasswords, onChanged: b.setSavePasswords),
              ),
              _LinkRow(
                'Saved passwords',
                desc: 'See, copy or delete them',
                onTap: () => _push(context, const PasswordsPage()),
              ),
            ],
          ),
          SettingsCard(
            icon: Icons.public_rounded,
            title: 'Pages',
            children: [
              SettingsRow(
                'Search with',
                first: true,
                child: Builder(
                  builder: (anchor) => SBtn(
                    size: BtnSize.sm,
                    onPressed: () async {
                      final e = await showSMenu<SearchEngine>(anchor, [
                        for (final e in SearchEngine.values)
                          SMenuItem(e, e.label, checked: e == s.search),
                      ]);
                      if (e != null) b.setSearch(e);
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(s.search.label),
                        const SizedBox(width: 4),
                        Icon(Icons.expand_more_rounded, size: 16, color: c.mid),
                      ],
                    ),
                  ),
                ),
              ),
              _LinkRow(
                'Userscripts',
                desc: s.scripts.isEmpty
                    ? 'Scripts of your own that change pages'
                    : '${s.scripts.where((u) => u.on).length} of ${s.scripts.length} on',
                onTap: () => _push(context, const ScriptsPage()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A setting that opens a page of its own.
class _LinkRow extends StatelessWidget {
  const _LinkRow(this.title, {this.desc, this.onTap, this.warn = false, this.first = false});

  final String title;
  final String? desc;
  final VoidCallback? onTap;
  final bool warn;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: SettingsRow(
        title,
        first: first,
        inline: true,
        desc: desc,
        descStyle: warn ? c.text.uiBase(color: c.amber).copyWith(fontSize: 12.5) : null,
        child: Icon(Icons.chevron_right_rounded, size: 20, color: c.mid),
      ),
    );
  }
}

/// How sites are looked up: the phone's DNS, or a server over HTTPS or TLS.
class _DnsRow extends ConsumerStatefulWidget {
  const _DnsRow();

  @override
  ConsumerState<_DnsRow> createState() => _DnsRowState();
}

class _DnsRowState extends ConsumerState<_DnsRow> {
  // made at once: a late one first read in dispose would read ref too late
  late final TextEditingController _custom;
  String? _result;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    _custom = TextEditingController(text: ref.read(browserProvider).dnsCustom);
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  Future<void> _test(BrowserState s) async {
    setState(() {
      _testing = true;
      _result = null;
    });
    final error = await ref.read(browserProvider.notifier).testDns(s.dnsMode, s.dnsServer);
    if (mounted) {
      setState(() {
        _testing = false;
        _result = error == null
            ? 'It answers.'
            : 'It doesn’t answer. Check the server’s address and your connection.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = ref.watch(browserProvider);
    final b = ref.read(browserProvider.notifier);
    final on = s.dnsMode != DnsMode.off;
    return SettingsRow(
      'Secure DNS',
      first: true,
      desc: on
          ? 'Sites are looked up with ${s.dnsProvider.label} ${s.dnsMode == DnsMode.doh ? 'over HTTPS' : 'over TLS'}, '
                'so the network can’t see or change them. Forms a page sends still use the phone’s DNS.'
          : 'Sites are looked up with the phone’s DNS.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // shrinks rather than overflows a narrow phone
          FittedBox(
            fit: BoxFit.scaleDown,
            child: SSegmented<DnsMode>(
              options: [for (final m in DnsMode.values) SOption(value: m, label: m.label)],
              value: s.dnsMode,
              onChanged: (m) {
                setState(() => _result = null);
                b.setDns(mode: m);
              },
            ),
          ),
          if (on) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Builder(
                  builder: (anchor) => SBtn(
                    size: BtnSize.sm,
                    onPressed: () async {
                      final p = await showSMenu<DnsProvider>(anchor, [
                        for (final p in DnsProvider.values)
                          SMenuItem(p, p.label, checked: p == s.dnsProvider),
                      ]);
                      if (p != null) {
                        setState(() => _result = null);
                        b.setDns(provider: p);
                      }
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(s.dnsProvider.label),
                        const SizedBox(width: 4),
                        Icon(Icons.expand_more_rounded, size: 16, color: c.mid),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SBtn(
                  size: BtnSize.sm,
                  kind: BtnKind.plain,
                  onPressed: _testing || s.dnsServer.isEmpty ? null : () => _test(s),
                  child: Text(_testing ? 'Testing…' : 'Test it'),
                ),
              ],
            ),
            if (s.dnsProvider == DnsProvider.custom) ...[
              const SizedBox(height: 10),
              BoxedField(
                controller: _custom,
                hint: s.dnsMode == DnsMode.doh ? 'https://dns.example/dns-query' : 'dns.example',
                onChanged: (v) => b.setDns(custom: v.trim()),
              ),
            ] else ...[
              const SizedBox(height: 8),
              Text(s.dnsServer, style: c.text.monoSm(color: c.low)),
            ],
            if (_result != null) ...[
              const SizedBox(height: 8),
              Text(
                _result!,
                style: c.text.uiSm(color: _result!.startsWith('It answers') ? c.mint : c.danger),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class FilterListsPage extends ConsumerWidget {
  const FilterListsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final s = ref.watch(browserProvider);
    final b = ref.read(browserProvider.notifier);
    return SubPage(
      title: 'Filter lists',
      count: '${s.lists.where((l) => l.on).length}',
      summary: s.updatingLists
          ? 'Fetching…'
          : '${fmtCount(s.ruleCount)} rules in use · fetched again every four days',
      actions: [
        SBtn(
          size: BtnSize.sm,
          onPressed: s.updatingLists ? null : () => b.updateLists(force: true),
          child: const Text('Fetch now'),
        ),
        const SizedBox(width: 6),
        SBtn(
          size: BtnSize.sm,
          icon: Icons.add_rounded,
          onPressed: () => _addList(context, ref),
          child: const Text('Add'),
        ),
      ],
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          for (final l in s.lists)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.line)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.name, style: c.text.uiBase(weight: FontWeight.w500)),
                        const SizedBox(height: 2),
                        Text(
                          l.error != null
                              ? 'Couldn’t fetch it. ${fetchProblem(l.error!)}'
                              : l.fetched == 0
                              ? (l.on ? 'Not fetched yet' : 'Off')
                              : 'Fetched ${timeAgo(DateTime.fromMillisecondsSinceEpoch(l.fetched))}',
                          style: c.text.uiSm(color: l.error != null ? c.amber : c.low),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  if (!l.builtIn)
                    SIconBtn(
                      icon: Icons.delete_outline_rounded,
                      size: 44,
                      tooltip: 'Remove list',
                      onPressed: () {
                        b.removeList(l.id);
                        say(
                          context,
                          'Removed ${l.name}',
                          undo: () => b.addList(l.name, l.url, on: l.on),
                        );
                      },
                    ),
                  const SizedBox(width: 4),
                  SToggle(value: l.on, onChanged: (v) => b.setList(l.id, v)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _addList(BuildContext context, WidgetRef ref) async {
    final typed = await _askFor(
      context,
      title: 'Add a filter list',
      fields: const [
        (label: 'Name', hint: 'My list', mono: false),
        (label: 'Address', hint: 'https://example.com/list.txt', mono: true),
      ],
      confirm: 'Add',
      check: (t) => fetchAddress(t.last) == null ? _notAnAddress : null,
    );
    if (typed == null) return;
    final url = fetchAddress(typed.last)!;
    final name = typed.first.trim();
    ref.read(browserProvider.notifier).addList(name.isEmpty ? hostOf(url) : name, url);
  }
}

const _notAnAddress = 'Type the address it’s at, such as example.com/list.txt';

/// Why something couldn't be fetched, from what went wrong with it.
String fetchProblem(Object error) {
  final text = '$error';
  if (RegExp(r'answered (\d+)').firstMatch(text)?.group(1) case final code?) {
    return code == '404'
        ? 'There’s nothing at that address.'
        : 'The site answered with error $code.';
  }
  if (text.contains('empty')) return 'It came back empty.';
  if (text.contains('isn’t a userscript')) return 'There’s no userscript at that address.';
  return 'Check the address and your connection.';
}

/// Asks for a line of text for each of [fields] in a small dialog, and returns
/// them; null when it's cancelled. [check] says what's wrong with them, and
/// keeps the dialog open until nothing is.
Future<List<String>?> _askFor(
  BuildContext context, {
  required String title,
  required List<({String label, String hint, bool mono})> fields,
  required String confirm,
  required String? Function(List<String> typed) check,
}) => showDialog<List<String>>(
  context: context,
  barrierColor: Colors.black.withValues(alpha: 0.66),
  builder: (_) => _FormDialog(title: title, fields: fields, confirm: confirm, check: check),
);

class _FormDialog extends StatefulWidget {
  const _FormDialog({
    required this.title,
    required this.fields,
    required this.confirm,
    required this.check,
  });

  final String title;
  final List<({String label, String hint, bool mono})> fields;
  final String confirm;
  final String? Function(List<String> typed) check;

  @override
  State<_FormDialog> createState() => _FormDialogState();
}

class _FormDialogState extends State<_FormDialog> {
  // its own, as the dialog is still on screen for a moment once it's answered
  late final _ctrls = [for (final _ in widget.fields) TextEditingController()];
  String? _wrong;

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    super.dispose();
  }

  void _confirm() {
    final typed = [for (final c in _ctrls) c.text];
    final wrong = widget.check(typed);
    if (wrong == null) return Navigator.pop(context, typed);
    setState(() => _wrong = wrong);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DialogPanel(
      title: widget.title,
      actions: [
        SBtn(
          kind: BtnKind.plain,
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        SBtn(kind: BtnKind.primary, onPressed: _confirm, child: Text(widget.confirm)),
      ],
      children: [
        for (final (i, f) in widget.fields.indexed) ...[
          const SizedBox(height: 14),
          Text(f.label, style: c.text.fieldLabel()),
          const SizedBox(height: 6),
          BoxedField(
            controller: _ctrls[i],
            hint: f.hint,
            mono: f.mono,
            onSubmitted: i == _ctrls.length - 1 ? (_) => _confirm() : null,
          ),
        ],
        if (_wrong != null) ...[
          const SizedBox(height: 8),
          Text(_wrong!, style: c.text.uiSm(color: c.amber)),
        ],
      ],
    );
  }
}

/// Keeps [child] open while something in it is unsaved, until the user says to
/// leave it.
class _KeepsEdits extends StatelessWidget {
  const _KeepsEdits({required this.unsaved, required this.child});

  final bool unsaved;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !unsaved,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop) return;
      final leave = await askFirst(
        context,
        title: 'Leave without saving?',
        text: 'What you changed here will be lost.',
        confirm: 'Leave',
        cancel: 'Keep editing',
      );
      if (leave && context.mounted) Navigator.of(context).pop();
    },
    child: child,
  );
}

class AllowedSitesPage extends ConsumerWidget {
  const AllowedSitesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final sites = ref.watch(browserProvider.select((s) => s.allowedSites));
    final b = ref.read(browserProvider.notifier);
    return SubPage(
      title: 'Sites nothing is blocked on',
      count: '${sites.length}',
      summary: sites.isEmpty ? null : 'Added from the menu on a page',
      child: sites.isEmpty
          ? const EmptyNote(
              icon: Icons.shield_outlined,
              title: 'Blocking works everywhere',
              text:
                  'If a page doesn’t work with it, open the browser’s menu there and tap '
                  'Don’t block on this site.',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 24),
              children: [
                for (final site in sites)
                  Container(
                    constraints: const BoxConstraints(minHeight: 52),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: c.line)),
                    ),
                    child: Row(
                      children: [
                        Expanded(child: Text(site, style: c.text.uiBase())),
                        SIconBtn(
                          icon: Icons.close_rounded,
                          size: 44,
                          tooltip: 'Block on this site again',
                          onPressed: () => b.removeAllowedSite(site),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

class HiddenElementsPage extends ConsumerWidget {
  const HiddenElementsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final hiding = ref.watch(browserProvider.select((s) => s.hiding));
    final b = ref.read(browserProvider.notifier);
    final sites = hiding.keys.toList()..sort();
    return SubPage(
      title: 'Hidden elements',
      count: '${hiding.values.fold(0, (n, l) => n + l.length)}',
      summary: sites.isEmpty ? null : 'Hidden by hand with Hide an element',
      child: sites.isEmpty
          ? const EmptyNote(
              icon: Icons.ads_click_rounded,
              title: 'Nothing hidden yet',
              text:
                  'To hide a banner or a box on a page, open the browser’s menu there and tap '
                  'Hide an element.',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 24),
              children: [
                for (final site in sites) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 14, bottom: 4),
                    child: Text(site, style: c.text.uiMd(weight: FontWeight.w600)),
                  ),
                  for (final sel in hiding[site]!)
                    Container(
                      constraints: const BoxConstraints(minHeight: 48),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: c.line)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              sel,
                              style: c.text.monoSm(color: c.soft),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          SIconBtn(
                            icon: Icons.close_rounded,
                            size: 44,
                            tooltip: 'Show it again',
                            onPressed: () => b.unhide(site, sel),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
    );
  }
}

class OwnRulesPage extends ConsumerStatefulWidget {
  const OwnRulesPage({super.key});

  @override
  ConsumerState<OwnRulesPage> createState() => _OwnRulesPageState();
}

class _OwnRulesPageState extends ConsumerState<OwnRulesPage> {
  late final _saved = ref.read(browserProvider).userRules;
  late final _ctrl = TextEditingController(text: _saved)..addListener(() => setState(() {}));

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return _KeepsEdits(
      unsaved: _ctrl.text != _saved,
      child: SubPage(
        title: 'Your own rules',
        summary:
            'One a line, as in a filter list: ||ads.example^ blocks a site, '
            'example.com##.banner hides an element',
        actions: [
          SBtn(
            kind: BtnKind.solid,
            size: BtnSize.sm,
            onPressed: () {
              ref.read(browserProvider.notifier).setUserRules(_ctrl.text);
              Navigator.of(context).pop();
            },
            child: const Text('Save'),
          ),
        ],
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.input,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line),
            ),
            child: TextField(
              controller: _ctrl,
              expands: true,
              maxLines: null,
              autocorrect: false,
              enableSuggestions: false,
              style: c.text.monoSm(color: c.hi),
              decoration: const InputDecoration(border: InputBorder.none, isDense: true),
            ),
          ),
        ),
      ),
    );
  }
}

/// The saved sign-ins: sites and names; a password shows after the screen lock.
class PasswordsPage extends ConsumerStatefulWidget {
  const PasswordsPage({super.key});

  @override
  ConsumerState<PasswordsPage> createState() => _PasswordsPageState();
}

class _PasswordsPageState extends ConsumerState<PasswordsPage> {
  bool _loaded = false;
  List<Map<Object?, Object?>> _logins = const [];
  List<String> _never = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final m = await BrowserChannel.call<Map<Object?, Object?>>('passwords') ?? const {};
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _logins = [for (final l in (m['logins'] as List? ?? const [])) l as Map<Object?, Object?>];
      _never = [...(m['never'] as List? ?? const []).cast<String>()];
    });
  }

  Future<void> _act(Map<Object?, Object?> l) async {
    final origin = l['origin'] as String, user = l['user'] as String;
    final pick = await showActionSheet<String>(
      context,
      title: '${user.isEmpty ? 'No user name' : user} · ${hostOf(origin)}',
      items: [
        const SheetItem('show', 'Show password', icon: Icons.visibility_outlined),
        const SheetItem('copy', 'Copy password', icon: Icons.content_copy_rounded),
        if (user.isNotEmpty)
          const SheetItem('user', 'Copy user name', icon: Icons.person_outline_rounded),
        null,
        const SheetItem('delete', 'Delete', icon: Icons.delete_outline_rounded, danger: true),
      ],
    );
    if (!mounted || pick == null) return;
    switch (pick) {
      case 'user':
        await Clipboard.setData(ClipboardData(text: user));
        if (mounted) say(context, 'User name copied');
      case 'delete':
        final sure = await askFirst(
          context,
          title: 'Delete this password?',
          text:
              'The sign-in for ${hostOf(origin)}${user.isEmpty ? '' : ' as $user'} goes from this '
              'phone. It can’t be brought back.',
          confirm: 'Delete',
        );
        if (!sure) return;
        await BrowserChannel.call('removePassword', {'origin': origin, 'user': user});
        await _load();
      case 'show' || 'copy':
        if (!await AndroidStorage.confirmOwner('Show a saved password')) return;
        final pw = await BrowserChannel.call<String>('password', {'origin': origin, 'user': user});
        if (pw == null || !mounted) return;
        if (pick == 'copy') {
          await BrowserChannel.call('copySecret', {'text': pw});
          if (mounted) say(context, 'Password copied');
        } else {
          await showDialog<void>(
            context: context,
            barrierColor: Colors.black.withValues(alpha: 0.66),
            builder: (d) {
              final c = d.colors;
              return DialogPanel(
                title: hostOf(origin),
                actions: [
                  SBtn(
                    kind: BtnKind.solid,
                    onPressed: () => Navigator.pop(d),
                    child: const Text('Done'),
                  ),
                ],
                children: [
                  if (user.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text('User name', style: c.text.fieldLabel()),
                    const SizedBox(height: 6),
                    SelectableText(user, style: c.text.monoSm(color: c.hi)),
                  ],
                  const SizedBox(height: 14),
                  Text('Password', style: c.text.fieldLabel()),
                  const SizedBox(height: 6),
                  SelectableText(pw, style: c.text.monoSm(color: c.hi)),
                ],
              );
            },
          );
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SubPage(
      title: 'Saved passwords',
      count: '${_logins.length}',
      summary: 'Encrypted on this phone. Showing one asks for the screen lock.',
      child: _loaded && _logins.isEmpty && _never.isEmpty
          ? const EmptyNote(
              icon: Icons.key_rounded,
              title: 'No saved passwords',
              text: 'When you sign in to a site, Shinsoku offers to save the password.',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 24),
              children: [
                for (final l in _logins)
                  InkWell(
                    onTap: () => _act(l),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 56),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: c.line)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(hostOf(l['origin'] as String), style: c.text.uiBase()),
                                const SizedBox(height: 2),
                                Text(
                                  (l['user'] as String).isEmpty
                                      ? 'No user name'
                                      : l['user'] as String,
                                  style: c.text.uiSm(color: c.low),
                                ),
                              ],
                            ),
                          ),
                          Icon(Icons.chevron_right_rounded, size: 20, color: c.mid),
                          const SizedBox(width: 8),
                        ],
                      ),
                    ),
                  ),
                if (_never.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 20, bottom: 4),
                    child: Text('Never saved for', style: c.text.uiMd(weight: FontWeight.w600)),
                  ),
                  for (final site in _never)
                    Container(
                      constraints: const BoxConstraints(minHeight: 52),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: c.line)),
                      ),
                      child: Row(
                        children: [
                          Expanded(child: Text(hostOf(site), style: c.text.uiBase())),
                          SBtn(
                            size: BtnSize.sm,
                            kind: BtnKind.plain,
                            onPressed: () async {
                              await BrowserChannel.call('allowAgain', {'origin': site});
                              await _load();
                            },
                            child: const Text('Offer again'),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
    );
  }
}

class ScriptsPage extends ConsumerWidget {
  const ScriptsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final scripts = ref.watch(browserProvider.select((s) => s.scripts));
    final b = ref.read(browserProvider.notifier);
    return SubPage(
      title: 'Userscripts',
      count: '${scripts.length}',
      summary: scripts.isEmpty ? null : 'They run on the pages their @match lines name',
      actions: [
        SBtn(
          size: BtnSize.sm,
          icon: Icons.add_rounded,
          onPressed: () => _add(context, ref),
          child: const Text('Add'),
        ),
      ],
      child: scripts.isEmpty
          ? const EmptyNote(
              icon: Icons.code_rounded,
              title: 'No userscripts yet',
              text:
                  'A userscript changes how the pages it names look or work. Add one from its '
                  'address, or write your own.',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              children: [
                for (final u in scripts)
                  InkWell(
                    onTap: () => _push(context, ScriptEditor(script: u)),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: c.line)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(u.meta.name, style: c.text.uiBase(weight: FontWeight.w500)),
                                const SizedBox(height: 2),
                                Text(
                                  u.meta.description.isNotEmpty
                                      ? u.meta.description
                                      : [
                                          ...u.meta.matches,
                                          ...u.meta.includes,
                                        ].join(', ').ifEmpty('Every page'),
                                  style: c.text.uiSm(color: c.low),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          SToggle(
                            value: u.on,
                            onChanged: (v) => b.saveScript(u.copyWith(on: v)),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final pick = await showActionSheet<String>(
      context,
      items: const [
        SheetItem('url', 'From an address (.user.js)', icon: Icons.link_rounded),
        SheetItem('new', 'Write one', icon: Icons.edit_outlined),
      ],
    );
    if (!context.mounted || pick == null) return;
    if (pick == 'new') {
      await _push(context, const ScriptEditor());
      return;
    }
    final typed = await _askFor(
      context,
      title: 'Add a userscript',
      fields: const [(label: 'Address', hint: 'https://example.com/script.user.js', mono: true)],
      confirm: 'Fetch',
      check: (t) => fetchAddress(t.single) == null
          ? 'Type the address it’s at, such as example.com/script.user.js'
          : null,
    );
    if (typed == null) return;
    final u = fetchAddress(typed.single)!;
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      final res = await (await client.getUrl(Uri.parse(u))).close();
      if (res.statusCode != 200) throw HttpException('The server answered ${res.statusCode}');
      final code = await res.transform(utf8.decoder).join();
      client.close();
      if (!code.contains('==UserScript==')) throw const FormatException('That isn’t a userscript');
      if (!context.mounted) return;
      await _push(
        context,
        ScriptEditor(
          script: UserScript(id: _newId(), code: code),
        ),
      );
    } catch (e) {
      if (context.mounted) say(context, 'Couldn’t fetch it. ${fetchProblem(e)}');
    }
  }
}

String _newId() => 'us${DateTime.now().microsecondsSinceEpoch}';

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

/// A userscript's code, to write or change; saved when Save is tapped.
class ScriptEditor extends ConsumerStatefulWidget {
  const ScriptEditor({super.key, this.script});

  /// Null for a new one.
  final UserScript? script;

  @override
  ConsumerState<ScriptEditor> createState() => _ScriptEditorState();
}

class _ScriptEditorState extends ConsumerState<ScriptEditor> {
  late final _saved = widget.script?.code ?? _template;
  late final _ctrl = TextEditingController(text: _saved)..addListener(() => setState(() {}));

  static const _template = '''// ==UserScript==
// @name        My script
// @match       https://example.com/*
// @run-at      document-end
// ==/UserScript==

''';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    final existing =
        widget.script != null &&
        ref.read(browserProvider).scripts.any((s) => s.id == widget.script!.id);
    // one just fetched isn't kept until it's saved, either
    return _KeepsEdits(
      unsaved: _ctrl.text != _saved || widget.script != null && !existing,
      child: SubPage(
        title: existing ? ScriptMeta.parse(_ctrl.text).name : 'New userscript',
        actions: [
          if (existing)
            SIconBtn(
              icon: Icons.delete_outline_rounded,
              size: 44,
              tooltip: 'Delete',
              color: c.danger,
              onPressed: () {
                final old = widget.script!;
                b.removeScript(old.id);
                say(context, 'Deleted ${old.meta.name}', undo: () => b.saveScript(old));
                Navigator.of(context).pop();
              },
            ),
          const SizedBox(width: 4),
          SBtn(
            kind: BtnKind.solid,
            size: BtnSize.sm,
            onPressed: () {
              final old = widget.script;
              b.saveScript(
                old == null
                    ? UserScript(
                        id: _newId(),
                        code: _ctrl.text,
                        added: DateTime.now().millisecondsSinceEpoch,
                      )
                    : old.copyWith(code: _ctrl.text),
              );
              Navigator.of(context).pop();
            },
            child: const Text('Save'),
          ),
        ],
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.input,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line),
            ),
            child: TextField(
              controller: _ctrl,
              expands: true,
              maxLines: null,
              autocorrect: false,
              enableSuggestions: false,
              style: c.text.monoSm(color: c.hi),
              decoration: const InputDecoration(border: InputBorder.none, isDense: true),
            ),
          ),
        ),
      ),
    );
  }
}
