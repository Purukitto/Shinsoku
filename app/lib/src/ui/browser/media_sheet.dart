import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../models/download_item.dart' show FileType;
import '../../providers/browser_provider.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/ext_chip.dart';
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

/// Opens the gallery over the browser with [items], at [start].
Future<void> openGallery(BuildContext context, List<SpottedMedia> items, int start) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GalleryPage(items: items, start: start),
      ),
    );

class _MediaSheet extends ConsumerStatefulWidget {
  const _MediaSheet();

  @override
  ConsumerState<_MediaSheet> createState() => _MediaSheetState();
}

class _MediaSheetState extends ConsumerState<_MediaSheet> {
  bool? _pictures;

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
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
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
                    onPressed: media.isEmpty
                        ? null
                        : () {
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
            if (showPictures && pictures.length > 1)
              Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.line)),
                ),
                child: SBtn(
                  icon: Icons.download_rounded,
                  onPressed: () {
                    Navigator.pop(context);
                    ref.read(browserProvider.notifier).downloadAll(pictures);
                  },
                  child: Text('Download all ${pictures.length} pictures'),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _VideoList extends ConsumerWidget {
  const _VideoList({required this.videos});

  final List<SpottedMedia> videos;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    return ListView(
      shrinkWrap: true,
      children: [
        for (final (i, m) in videos.indexed)
          InkWell(
            onTap: () => openGallery(context, videos, i),
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 10, 16, 10),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.line)),
              ),
              child: Row(
                children: [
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
      ],
    );
  }
}

class _PictureGrid extends StatelessWidget {
  const _PictureGrid({required this.pictures});

  final List<SpottedMedia> pictures;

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
      itemBuilder: (context, i) => GestureDetector(
        onTap: () => openGallery(context, pictures, i),
        child: _Thumb(media: pictures[i]),
      ),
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
