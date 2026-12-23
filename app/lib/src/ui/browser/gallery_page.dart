import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../providers/browser_provider.dart';
import '../../theme/app_theme.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/s_btn.dart';
import 'media_sheet.dart';

/// Draws the gallery's feed in place of its WebView, where there is none
/// (tests, the screenshot gallery).
@visibleForTesting
Widget Function(List<SpottedMedia> items, int at)? debugFeedBuilder;

/// The gallery: what a page shows and plays, one to a screen, swiped through
/// upwards. The feed is a WebView loaded as the page (`Viewer.kt`), so it plays
/// and shows what the page did; around it, which one this is, and Download.
class GalleryPage extends ConsumerStatefulWidget {
  const GalleryPage({super.key, required this.items, this.start = 0});

  final List<SpottedMedia> items;
  final int start;

  @override
  ConsumerState<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends ConsumerState<GalleryPage> with WidgetsBindingObserver {
  late int _at = widget.start.clamp(0, widget.items.length - 1);
  StreamSubscription<int>? _sub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sub = ref.read(browserProvider.notifier).viewerAt.listen((i) {
      if (mounted && i < widget.items.length) setState(() => _at = i);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    super.dispose();
  }

  // a video doesn't play on once the app is out of sight
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) ref.read(browserProvider.notifier).pauseViewer();
  }

  @override
  Widget build(BuildContext context) {
    // black whatever the theme: what's shown is the page's own colours
    return Theme(
      data: AppTheme.dark(SAccent.volt, pureBlack: true),
      child: Builder(builder: _build),
    );
  }

  Widget _build(BuildContext context) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    final items = widget.items;
    final m = items[_at];
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            Positioned.fill(
              child: debugFeedBuilder?.call(items, _at) ?? _Feed(items: items, start: widget.start),
            ),
            // which one, and leaving
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: SafeArea(
                bottom: false,
                child: Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  color: const Color(0xB3000000),
                  child: Row(
                    children: [
                      SIconBtn(
                        icon: Icons.close_rounded,
                        size: 44,
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 4),
                      Text('${_at + 1} / ${items.length}', style: c.text.monoBase(color: c.hi)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: items.length > 1
                              // shrinks rather than overflows with large text
                              ? FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: SBtn(
                                    size: BtnSize.sm,
                                    kind: BtnKind.ghost,
                                    icon: Icons.download_rounded,
                                    onPressed: () => showMediaPicker(context, items),
                                    child: const Text('Download multiple'),
                                  ),
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ),
                ),
              ),
            ),
            // what it is, and taking it
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                color: const Color(0xB3000000),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                m.name,
                                style: c.text.uiMd(color: c.hi),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [m.kindLabel, ?m.size, hostOf(m.url)].join(' · '),
                                style: c.text.uiSm(color: c.mid),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        SBtn(
                          kind: BtnKind.primary,
                          icon: Icons.download_rounded,
                          // a picture was just looked at: no dialog to go through
                          onPressed: () => m.image ? b.downloadMany([m]) : b.downloadMedia(m),
                          child: const Text('Download'),
                        ),
                      ],
                    ),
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

/// The feed itself: the gallery's WebView, from `Viewer.kt`.
class _Feed extends ConsumerWidget {
  const _Feed({required this.items, required this.start});

  final List<SpottedMedia> items;
  final int start;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (defaultTargetPlatform != TargetPlatform.android) return const SizedBox.shrink();
    final tab = ref.read(browserProvider).current;
    final safe = MediaQuery.paddingOf(context);
    // made once: the feed scrolls itself, and says where it is
    return PlatformViewLink(
      key: const ValueKey('gallery'),
      viewType: 'shinsoku/viewer',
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
          viewType: 'shinsoku/viewer',
          layoutDirection: TextDirection.ltr,
          creationParams: {
            'tab': tab,
            'start': start,
            // the bars over it, in the same units the feed's page uses
            'top': (safe.top + 56).round(),
            'bottom': (safe.bottom + 64).round(),
            'items': [for (final m in items) m.toMap()],
          },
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
