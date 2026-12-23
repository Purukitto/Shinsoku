import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../providers/browser_provider.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/action_sheet.dart';
import '../widgets/messages.dart';
import '../widgets/s_btn.dart';
import 'auth_dialog.dart';
import 'browser_banners.dart';
import 'browser_pages.dart';
import 'failed_page.dart';
import 'media_sheet.dart';
import 'start_page.dart';

/// The built-in browser (Android): an address bar and the page; its tools are
/// [BrowserToolBar]. Downloads it catches go to the Add dialog (see
/// `BrowserNotifier.downloads`, which the shell listens to).
class BrowserScreen extends ConsumerStatefulWidget {
  const BrowserScreen({super.key, required this.onLeave});

  /// Back with nowhere left to go back to in the page.
  final VoidCallback onLeave;

  @override
  ConsumerState<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends ConsumerState<BrowserScreen> {
  StreamSubscription<PagePress>? _presses;
  StreamSubscription<AuthAsk>? _asks;
  final _address = FocusNode();

  @override
  void initState() {
    super.initState();
    final b = ref.read(browserProvider.notifier);
    b.start();
    _presses = b.presses.listen(_onPress);
    _asks = b.asks.listen((ask) {
      if (mounted) showAuthDialog(context, _b, ask);
    });
  }

  @override
  void dispose() {
    _presses?.cancel();
    _asks?.cancel();
    _address.dispose();
    super.dispose();
  }

  BrowserNotifier get _b => ref.read(browserProvider.notifier);

  Future<void> _onPress(PagePress p) async {
    if (!mounted || p.tab != ref.read(browserProvider).current) return;
    final link = p.link, image = p.image;
    final incognito = ref.read(browserProvider).tab?.incognito ?? false;
    final picked = await showActionSheet<String>(
      context,
      title: link ?? image,
      items: [
        if (link != null) ...[
          const SheetItem('tab', 'Open in a new tab', icon: Icons.add_box_outlined),
          if (!incognito)
            const SheetItem(
              'private',
              'Open in a private tab',
              icon: Icons.visibility_off_outlined,
            ),
          const SheetItem('download', 'Download link', icon: Icons.download_rounded),
          const SheetItem('copy', 'Copy link', icon: Icons.content_copy_rounded),
        ],
        if (image != null) ...[
          if (link != null) null,
          const SheetItem('image', 'Download image', icon: Icons.image_outlined),
          const SheetItem('imageTab', 'Open image in a new tab', icon: Icons.open_in_new_rounded),
        ],
      ],
    );
    switch (picked) {
      case 'tab':
        _b.newTab(url: link!, incognito: incognito, opener: p.tab);
      case 'private':
        _b.newTab(url: link!, incognito: true, opener: p.tab);
      case 'download':
        _b.downloadLink(link!);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: link!));
        if (mounted) say(context, 'Link copied');
      case 'image':
        _b.downloadLink(image!);
      case 'imageTab':
        _b.newTab(url: image!, incognito: incognito, opener: p.tab);
    }
  }

  /// Back closes what's open over the page, then goes back in it.
  void _back() {
    final s = ref.read(browserProvider);
    if (_address.hasFocus) return _address.unfocus();
    if (s.picking) return _b.cancelPicking();
    if (s.finding) return _b.stopFind();
    if (!_b.back()) widget.onLeave();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = ref.watch(browserProvider.select((s) => (s.started, s.tab)));
    final tab = s.$2;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: ColoredBox(
        color: c.bg0,
        child: Column(
          children: [
            AddressBar(tab: tab, focus: _address),
            _LoadLine(tab: tab),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: tab == null || tab.asleep
                        ? const SizedBox.shrink()
                        : tab.url.isEmpty
                        ? StartPage(incognito: tab.incognito)
                        : _PageView(key: ValueKey(tab.id), tab: tab.id),
                  ),
                  if (tab?.failed case final failed?)
                    Positioned.fill(
                      child: FailedPage(url: failed.url, kind: failed.kind, onRetry: _b.reload),
                    ),
                  const Positioned(left: 0, right: 0, bottom: 0, child: BrowserBanner()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The address, or what's being typed in its place, and reload or stop.
class AddressBar extends ConsumerStatefulWidget {
  const AddressBar({super.key, required this.tab, required this.focus});

  final BrowserTab? tab;
  final FocusNode focus;

  @override
  ConsumerState<AddressBar> createState() => _AddressBarState();
}

class _AddressBarState extends ConsumerState<AddressBar> {
  final _ctrl = TextEditingController();
  FocusNode get _focus => widget.focus;

  @override
  void initState() {
    super.initState();
    _ctrl.text = widget.tab?.url ?? '';
    _focus.addListener(_onFocus);
    _ctrl.addListener(_redraw);
  }

  void _redraw() => setState(() {});

  void _onFocus() {
    if (_focus.hasFocus) {
      _ctrl.selection = TextSelection(baseOffset: 0, extentOffset: _ctrl.text.length);
    } else {
      _ctrl.text = widget.tab?.url ?? '';
    }
    setState(() {});
  }

  @override
  void didUpdateWidget(AddressBar old) {
    super.didUpdateWidget(old);
    final url = widget.tab?.url ?? '';
    if (!_focus.hasFocus && _ctrl.text != url) {
      // while building, which a listener may not redraw in
      _ctrl.removeListener(_redraw);
      _ctrl.text = url;
      _ctrl.addListener(_redraw);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    final tab = widget.tab;
    final url = tab?.url ?? '';
    final secure = url.startsWith('https://');
    final editing = _focus.hasFocus;
    final private = tab?.incognito ?? false;
    return Container(
      height: 56,
      padding: const EdgeInsets.only(left: 12, right: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: 46,
              padding: const EdgeInsets.only(left: 12),
              decoration: BoxDecoration(
                color: c.input,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: editing ? c.lineHi : c.line),
              ),
              child: Row(
                children: [
                  if (private) ...[
                    Icon(Icons.visibility_off_outlined, size: 15, color: c.soft),
                    const SizedBox(width: 6),
                  ],
                  Icon(
                    editing || url.isEmpty
                        ? Icons.search_rounded
                        : secure
                        ? Icons.lock_outline_rounded
                        : Icons.info_outline_rounded,
                    size: 15,
                    color: editing || url.isEmpty || secure ? c.low : c.amber,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        TextField(
                          controller: _ctrl,
                          focusNode: _focus,
                          style: c.text.uiBase(
                            color: editing || url.isEmpty ? c.hi : Colors.transparent,
                          ),
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.go,
                          autocorrect: false,
                          enableSuggestions: false,
                          // the keyboard doesn't learn what's typed in private
                          enableIMEPersonalizedLearning: !private,
                          maxLines: 1,
                          decoration: InputDecoration(
                            hintText: 'Search or type an address',
                            hintStyle: c.text.uiBase(color: c.low),
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                          ),
                          onSubmitted: (text) {
                            b.go(text);
                            _focus.unfocus();
                          },
                        ),
                        if (!editing && url.isNotEmpty)
                          IgnorePointer(child: ExcludeSemantics(child: _ShownAddress(url))),
                      ],
                    ),
                  ),
                  if (editing && _ctrl.text.isNotEmpty)
                    Semantics(
                      button: true,
                      label: 'Clear',
                      child: GestureDetector(
                        onTap: _ctrl.clear,
                        behavior: HitTestBehavior.opaque,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Icon(Icons.close_rounded, size: 16, color: c.mid),
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 12),
                ],
              ),
            ),
          ),
          const SizedBox(width: 2),
          if (editing)
            SIconBtn(
              icon: Icons.arrow_back_rounded,
              size: 44,
              tooltip: 'Cancel',
              onPressed: _focus.unfocus,
            )
          else if (tab?.loading ?? false)
            SIconBtn(icon: Icons.close_rounded, size: 44, tooltip: 'Stop', onPressed: b.stop)
          else
            SIconBtn(
              icon: Icons.refresh_rounded,
              size: 44,
              tooltip: 'Reload',
              onPressed: url.isEmpty ? null : b.reload,
            ),
        ],
      ),
    );
  }
}

/// An address at rest: whose site it is first, then the rest of it dimmer. A
/// long name gives up its front, as the end is what says whose it is.
class _ShownAddress extends StatelessWidget {
  const _ShownAddress(this.url);

  final String url;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final u = Uri.tryParse(url);
    // whole, as it's drawn, so what's measured is what shows
    final style = DefaultTextStyle.of(context).style.merge(c.text.uiBase(color: c.hi));
    if (u == null || u.host.isEmpty) {
      return Text(url, style: style, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    final port = u.hasPort ? ':${u.port}' : '';
    final after = url.indexOf('/', url.indexOf('://') + 3);
    final rest = after < 0 || after == url.length - 1 ? '' : url.substring(after);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        bool fits(String text) {
          final p = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final ok = p.width <= box.maxWidth;
          p.dispose();
          return ok;
        }

        return Text.rich(
          TextSpan(
            children: [
              // leaving room for the … that ends the rest
              TextSpan(
                text: shownHost('${hostOf(url)}$port', (t) => fits(rest.isEmpty ? t : '$t…')),
              ),
              TextSpan(
                text: rest,
                style: TextStyle(color: c.low),
              ),
            ],
          ),
          style: style,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
}

/// How far the page has loaded: the accent line while it moves.
class _LoadLine extends StatelessWidget {
  const _LoadLine({required this.tab});

  final BrowserTab? tab;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final loading = tab?.loading ?? false;
    final p = (tab?.progress ?? 100) / 100;
    return SizedBox(
      height: 2,
      child: loading
          ? Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: p.clamp(0.05, 1.0),
                child: DecoratedBox(decoration: BoxDecoration(gradient: c.accentGradient)),
              ),
            )
          : null,
    );
  }
}

/// Draws a page in place of the WebView, where there is none (tests, the
/// screenshot gallery).
@visibleForTesting
Widget Function(String tab)? debugPageBuilder;

/// The tab's WebView, which lives in Android with the tab; this only shows it.
class _PageView extends StatelessWidget {
  const _PageView({super.key, required this.tab});

  final String tab;

  @override
  Widget build(BuildContext context) {
    if (debugPageBuilder case final page?) return page(tab);
    if (defaultTargetPlatform != TargetPlatform.android) return const SizedBox.shrink();
    return PlatformViewLink(
      viewType: 'shinsoku/web',
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{
          Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
        },
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (params) {
        final controller = PlatformViewsService.initSurfaceAndroidView(
          id: params.id,
          viewType: 'shinsoku/web',
          layoutDirection: TextDirection.ltr,
          creationParams: {'tab': tab},
          creationParamsCodec: const StandardMessageCodec(),
          onFocus: () => params.onFocusChanged(true),
        );
        controller
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..create();
        return controller;
      },
    );
  }
}

/// Back, forward, what the page shows and plays, the tabs, and the menu. The
/// shell puts it above its own tabs while the browser is open.
class BrowserToolBar extends ConsumerWidget {
  const BrowserToolBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    final s = ref.watch(
      browserProvider.select(
        (s) => (
          back: s.canGoBack,
          forward: s.tab?.forward ?? false,
          media: s.tab?.media.length ?? 0,
          tabs: s.tabs.length,
          incognito: s.tab?.incognito ?? false,
        ),
      ),
    );
    return Container(
      height: 52,
      decoration: BoxDecoration(
        color: c.bg1,
        border: Border(top: BorderSide(color: c.line)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          SIconBtn(
            icon: Icons.arrow_back_rounded,
            size: 44,
            tooltip: 'Back',
            onPressed: s.back ? b.back : null,
          ),
          SIconBtn(
            icon: Icons.arrow_forward_rounded,
            size: 44,
            tooltip: 'Forward',
            onPressed: s.forward ? b.forward : null,
          ),
          _CountButton(
            icon: Icons.perm_media_outlined,
            count: s.media,
            tooltip: s.media == 0
                ? 'No video or pictures on this page'
                : 'Video and pictures on this page',
            // the one place colour says "something here to take"
            tint: s.media > 0 ? c.accent : null,
            onPressed: s.media == 0 ? null : () => showMediaSheet(context, ref),
          ),
          _CountButton(
            icon: s.incognito ? Icons.visibility_off_outlined : Icons.filter_none_rounded,
            count: s.tabs,
            tooltip: 'Tabs',
            always: true,
            onPressed: () => showTabsSheet(context, ref),
          ),
          SIconBtn(
            icon: Icons.more_vert_rounded,
            size: 44,
            tooltip: 'Menu',
            onPressed: () => showBrowserMenu(context, ref),
          ),
        ],
      ),
    );
  }
}

/// An icon button with a number beside it.
class _CountButton extends StatelessWidget {
  const _CountButton({
    required this.icon,
    required this.count,
    required this.tooltip,
    this.onPressed,
    this.tint,
    this.always = false,
  });

  final IconData icon;
  final int count;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? tint;

  /// Shows the count when it is 0, too.
  final bool always;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = onPressed == null ? c.faint : tint ?? c.mid;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 52,
          height: 44,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 19, color: color),
              if (always || count > 0) ...[
                const SizedBox(width: 4),
                Text(
                  count > 99 ? '99+' : '$count',
                  style: c.text.monoSm(color: onPressed == null ? c.low : tint ?? c.soft),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
