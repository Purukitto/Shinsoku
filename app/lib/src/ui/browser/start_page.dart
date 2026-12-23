import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../models/format.dart';
import '../../providers/browser_provider.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import '../widgets/s_btn.dart';

/// A new tab: the bookmarks and the pages last visited. A private tab says
/// what private means here instead of showing the history.
class StartPage extends ConsumerWidget {
  const StartPage({super.key, required this.incognito});

  final bool incognito;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    final s = ref.watch(browserProvider.select((s) => (s.bookmarks, s.history, s.privateProfiles)));
    final (marks, history, ownCookies) = s;
    // one line a page, the latest visit
    final seen = <String>{};
    final recent = [
      for (final v in history)
        if (seen.add(v.url)) v,
    ].take(8).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 120),
      children: [
        Text(incognito ? 'Private tab' : 'New tab', style: c.text.head(size: 20)),
        const SizedBox(height: 6),
        Text(
          incognito
              ? 'Pages you open here stay out of the history, and their cookies and site data '
                    'go when you close the last private tab. Downloads are still kept.'
                    '${ownCookies ? '' : ' This phone’s WebView can’t keep private cookies apart, '
                              'so sites can still see cookies from your other tabs.'}'
              : 'Search or type an address above. Downloads a page starts come to Shinsoku.',
          style: c.text.uiBase(color: c.mid),
        ),
        if (marks.isNotEmpty) ...[
          const SizedBox(height: 24),
          _Heading('Bookmarks', count: marks.length),
          for (final m in marks.take(12))
            PageLine(title: m.title, url: m.url, onTap: () => b.open(m.url)),
        ],
        if (!incognito && recent.isNotEmpty) ...[
          const SizedBox(height: 24),
          _Heading('Recent', count: null),
          for (final v in recent)
            PageLine(
              title: v.title,
              url: v.url,
              trailing: timeAgo(v.at),
              onTap: () => b.open(v.url),
            ),
        ],
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {required this.count});

  final String text;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Text(text, style: c.text.uiMd(weight: FontWeight.w600)),
          if (count != null) ...[
            const SizedBox(width: 8),
            Text('$count', style: c.text.monoSm(color: c.low)),
          ],
        ],
      ),
    );
  }
}

/// A page in a list: its title and site, between hairlines.
class PageLine extends StatelessWidget {
  const PageLine({
    super.key,
    required this.title,
    required this.url,
    this.trailing,
    this.onTap,
    this.onMore,
  });

  final String title;
  final String url;
  final String? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      onLongPress: onMore,
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.line)),
        ),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.bg2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line),
              ),
              child: Text(
                hostOf(url).isEmpty ? '·' : hostOf(url)[0].toUpperCase(),
                style: c.text.monoSm(color: c.soft),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    title.isEmpty ? hostOf(url) : title,
                    style: c.text.uiBase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    url,
                    style: c.text.uiSm(color: c.low),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              Text(trailing!, style: c.text.uiSm(color: c.low)),
            ],
            if (onMore != null)
              SIconBtn(
                icon: Icons.more_horiz_rounded,
                size: 44,
                tooltip: 'More',
                onPressed: onMore,
              ),
          ],
        ),
      ),
    );
  }
}
