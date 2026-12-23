import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../models/download_item.dart' show FileType;
import '../../providers/browser_provider.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/ext_chip.dart';
import '../widgets/messages.dart';
import '../widgets/s_btn.dart';
import '../widgets/segmented_control.dart';
import 'gallery_page.dart';

/// What the current page shows and plays, to look at before downloading:
/// its videos (with their posters) and its pictures, and the gallery of all
/// of it.
Future<void> showMediaSheet(BuildContext context, WidgetRef ref) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: context.colors.bg1,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => const _MediaSheet(),
);

/// Picks which of [items] to download, as the gallery's Download multiple.
Future<void> showMediaPicker(BuildContext context, List<SpottedMedia> items) =>
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.bg1,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => _SheetFrame(
        child: MediaPicker(items: items, onCancel: () => Navigator.pop(sheet)),
      ),
    );

/// Opens the gallery over the browser with [items], at [start].
Future<void> openGallery(BuildContext context, List<SpottedMedia> items, int start) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GalleryPage(items: items, start: start),
      ),
    );

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
      child: child,
    ),
  );
}

class _MediaSheet extends ConsumerStatefulWidget {
  const _MediaSheet();

  @override
  ConsumerState<_MediaSheet> createState() => _MediaSheetState();
}

class _MediaSheetState extends ConsumerState<_MediaSheet> {
  bool? _pictures;

  /// What there is to choose from while downloading several: the section as it
  /// stood then, so a page still loading doesn't change it underfoot.
  List<SpottedMedia>? _choosing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final media = ref.watch(browserProvider.select((s) => s.tab?.media ?? const <SpottedMedia>[]));
    final videos = [
      for (final m in media)
        if (!m.image) m,
    ];
    final pictures = [
      for (final m in media)
        if (m.image) m,
    ];
    // the kind there is, videos first when there are both
    final showPictures = _pictures ?? videos.isEmpty;
    final both = videos.isNotEmpty && pictures.isNotEmpty;
    final section = showPictures ? pictures : videos;
    if (_choosing case final items?) {
      return PopScope(
        // back returns to the sheet first
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _choosing = null);
        },
        child: _SheetFrame(
          child: MediaPicker(items: items, onCancel: () => setState(() => _choosing = null)),
        ),
      );
    }
    // the page moved on under the sheet
    if (media.isEmpty) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.only(top: 16),
          child: EmptyNote(
            icon: Icons.perm_media_outlined,
            title: 'Nothing on this page any more',
            text: 'Videos and pictures show up here as the page loads them.',
          ),
        ),
      );
    }
    return _SheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 16, 4),
            child: Row(
              children: [
                Expanded(child: Text('On this page', style: c.text.head(size: 17))),
                SBtn(
                  size: BtnSize.sm,
                  icon: Icons.view_day_outlined,
                  onPressed: () {
                    Navigator.pop(context);
                    openGallery(context, media, 0);
                  },
                  child: const Text('Gallery'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Text(
              'Tap one to see it first. A stream is saved as one video file.',
              style: c.text.uiSm(color: c.low),
            ),
          ),
          if (both)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SSegmented<bool>(
                  value: showPictures,
                  onChanged: (v) => setState(() => _pictures = v),
                  options: [
                    SOption(value: false, label: 'Videos  ${videos.length}'),
                    SOption(value: true, label: 'Pictures  ${pictures.length}'),
                  ],
                ),
              ),
            ),
          Flexible(
            child: showPictures ? _PictureGrid(pictures: pictures) : _VideoList(videos: videos),
          ),
          if (section.length > 1)
            Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.line)),
              ),
              child: SBtn(
                icon: Icons.download_rounded,
                onPressed: () => setState(() => _choosing = section),
                child: const Text('Download multiple'),
              ),
            ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// Choosing which of [items] to download: all of them to begin with, each one
/// checked or not with a tap, and Download with how many are left.
class MediaPicker extends ConsumerStatefulWidget {
  const MediaPicker({super.key, required this.items, required this.onCancel});

  final List<SpottedMedia> items;
  final VoidCallback onCancel;

  @override
  ConsumerState<MediaPicker> createState() => _MediaPickerState();
}

class _MediaPickerState extends ConsumerState<MediaPicker> {
  late final Set<SpottedMedia> _checked = {...widget.items};

  void _toggle(SpottedMedia m) =>
      setState(() => _checked.contains(m) ? _checked.remove(m) : _checked.add(m));

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final items = widget.items;
    final what = items.every((m) => m.image)
        ? 'pictures'
        : items.any((m) => m.image)
        ? 'items'
        : 'videos';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 16, 8),
          child: Row(
            children: [
              Expanded(child: Text('Choose $what', style: c.text.head(size: 17))),
              SBtn(
                kind: BtnKind.plain,
                size: BtnSize.sm,
                onPressed: widget.onCancel,
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              SBtn(
                size: BtnSize.sm,
                icon: Icons.check_box_outlined,
                disabled: _checked.length == items.length,
                onPressed: () => setState(() => _checked.addAll(items)),
                child: const Text('Check all'),
              ),
              SBtn(
                size: BtnSize.sm,
                icon: Icons.check_box_outline_blank_rounded,
                disabled: _checked.isEmpty,
                onPressed: () => setState(_checked.clear),
                child: const Text('Uncheck all'),
              ),
            ],
          ),
        ),
        Flexible(
          // names tell videos apart, pictures tell themselves apart
          child: what == 'videos'
              ? _VideoList(videos: items, checked: _checked, onToggle: _toggle)
              : _PictureGrid(pictures: items, checked: _checked, onToggle: _toggle),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.line)),
          ),
          child: SBtn(
            kind: BtnKind.primary,
            icon: Icons.download_rounded,
            disabled: _checked.isEmpty,
            onPressed: () {
              Navigator.pop(context);
              // in the page's order, whatever order they were checked in
              ref.read(browserProvider.notifier).downloadMany([
                for (final m in items)
                  if (_checked.contains(m)) m,
              ]);
            },
            child: Text('Download (${_checked.length})'),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// A checkbox to look at; what it's on takes the tap.
class _Check extends StatelessWidget {
  const _Check(this.on);

  final bool on;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        // its own ground, as it may sit on any picture
        color: on ? c.hi : c.bg1,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: on ? c.hi : c.mid, width: 1.5),
      ),
      child: on ? Icon(Icons.check_rounded, size: 16, color: c.bg1) : null,
    );
  }
}

class _VideoList extends ConsumerWidget {
  const _VideoList({required this.videos, this.checked, this.onToggle});

  final List<SpottedMedia> videos;

  /// Which are chosen, while choosing; a tap then calls [onToggle].
  final Set<SpottedMedia>? checked;
  final ValueChanged<SpottedMedia>? onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    return ListView(
      shrinkWrap: true,
      children: [
        for (final (i, m) in videos.indexed)
          Semantics(
            checked: checked?.contains(m),
            child: InkWell(
              onTap: () => checked == null ? openGallery(context, videos, i) : onToggle?.call(m),
              child: Container(
                padding: const EdgeInsets.fromLTRB(20, 10, 16, 10),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.line)),
                ),
                child: Row(
                  children: [
                    if (checked case final checked?) ...[
                      _Check(checked.contains(m)),
                      const SizedBox(width: 14),
                    ],
                    _Thumb(media: m, width: 88, height: 54),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.name,
                            style: c.text.uiBase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [m.kindLabel, ?m.size, hostOf(m.url)].join(' · '),
                            style: c.text.uiSm(color: c.low),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    if (checked == null)
                      SIconBtn(
                        icon: Icons.download_rounded,
                        size: 44,
                        tooltip: 'Download',
                        onPressed: () {
                          Navigator.pop(context);
                          b.downloadMedia(m);
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _PictureGrid extends StatelessWidget {
  const _PictureGrid({required this.pictures, this.checked, this.onToggle});

  final List<SpottedMedia> pictures;

  /// Which are chosen, while choosing; a tap then calls [onToggle].
  final Set<SpottedMedia>? checked;
  final ValueChanged<SpottedMedia>? onToggle;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
      ),
      itemCount: pictures.length,
      itemBuilder: (context, i) {
        final m = pictures[i];
        final on = checked?.contains(m);
        return Semantics(
          label: m.name,
          checked: on,
          button: on == null,
          child: GestureDetector(
            onTap: () => on == null ? openGallery(context, pictures, i) : onToggle?.call(m),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Opacity(
                  opacity: on == false ? 0.45 : 1,
                  child: _Thumb(media: m),
                ),
                if (on != null) Positioned(left: 6, top: 6, child: _Check(on)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Draws a thumbnail in place of fetching it (tests, the screenshot gallery).
@visibleForTesting
Widget Function(SpottedMedia media)? debugThumbBuilder;

/// A picture of [media]: itself for a picture, its poster for a video, else
/// its kind.
class _Thumb extends StatelessWidget {
  const _Thumb({required this.media, this.width, this.height});

  final SpottedMedia media;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final chip = Center(
      child: ExtChip(
        name: media.stream ? 'stream.m3u8' : media.name,
        type: media.kind == 'audio'
            ? FileType.audio
            : media.image
            ? FileType.image
            : FileType.video,
        size: 34,
      ),
    );
    final thumb = media.thumb;
    return Container(
      width: width,
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.bg2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (debugThumbBuilder case final draw?)
            draw(media)
          else if (thumb.isEmpty)
            chip
          else
            _Fetched(url: thumb, orElse: chip),
          if (!media.image)
            Center(
              child: Container(
                width: 28,
                height: 28,
                decoration: const BoxDecoration(color: Color(0x99000000), shape: BoxShape.circle),
                child: const Icon(Icons.play_arrow_rounded, size: 18, color: Colors.white),
              ),
            ),
        ],
      ),
    );
  }
}

/// The picture at [url], fetched by the browser as the page fetched it (its
/// cookies, referrer and DNS), or [orElse] until and unless it comes.
class _Fetched extends ConsumerStatefulWidget {
  const _Fetched({required this.url, required this.orElse});

  final String url;
  final Widget orElse;

  @override
  ConsumerState<_Fetched> createState() => _FetchedState();
}

class _FetchedState extends ConsumerState<_Fetched> {
  late Future<Uint8List?> _bytes = _fetch();

  Future<Uint8List?> _fetch() => ref.read(browserProvider.notifier).picture(widget.url);

  @override
  void didUpdateWidget(_Fetched old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _bytes = _fetch();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (_, got) => switch (got.data) {
      null => widget.orElse,
      final bytes => Image.memory(
        bytes,
        fit: BoxFit.cover,
        cacheWidth: 360,
        errorBuilder: (_, _, _) => widget.orElse,
      ),
    },
  );
}
