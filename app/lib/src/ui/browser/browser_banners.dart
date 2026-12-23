import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/browser.dart';
import '../../providers/browser_provider.dart';
import '../../theme/colors.dart';
import '../../platform.dart';
import '../../theme/text_styles.dart';
import '../widgets/action_sheet.dart';
import '../widgets/messages.dart';
import '../widgets/s_btn.dart';

/// What the page asks about, one thing at a time, in a bar over its bottom
/// edge: hiding an element, finding on the page, saving a sign-in, a blocked
/// pop-up, or filling a saved sign-in. Waiting for a new link lasts across
/// pages, so it shrinks to a line above any of those.
class BrowserBanner extends ConsumerWidget {
  const BrowserBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(browserProvider);
    final b = ref.read(browserProvider.notifier);
    final c = context.colors;
    final tab = s.tab;
    final Widget? body = switch (s) {
      _ when s.picking => _Line(
        icon: Icons.ads_click_rounded,
        title: s.picked == null ? 'Tap what to hide' : s.picked!.label,
        detail: s.picked?.selector ?? 'It stays hidden on ${hostOf(tab?.url ?? '')} from now on.',
        mono: s.picked != null,
        actions: [
          SBtn(
            kind: BtnKind.plain,
            size: BtnSize.sm,
            onPressed: b.cancelPicking,
            child: const Text('Cancel'),
          ),
          if (s.picked != null) ...[
            SBtn(size: BtnSize.sm, onPressed: b.pickBigger, child: const Text('Bigger')),
            SBtn(
              kind: BtnKind.primary,
              size: BtnSize.sm,
              onPressed: () {
                final hid = b.hidePicked();
                if (hid == null) return;
                say(context, 'Hidden on ${hid.host}', undo: () => b.unhide(hid.host, hid.selector));
              },
              child: const Text('Hide'),
            ),
          ],
        ],
      ),
      _ when s.finding => const _FindBar(),
      _ when s.offer != null => _Line(
        icon: Icons.key_rounded,
        title: s.offer!.update ? 'Update the saved password?' : 'Save the password?',
        detail: [if (s.offer!.user.isNotEmpty) s.offer!.user, hostOf(s.offer!.origin)].join(' · '),
        actions: [
          SBtn(
            kind: BtnKind.plain,
            size: BtnSize.sm,
            onPressed: () => b.answerOffer('never'),
            child: const Text('Never for this site'),
          ),
          SBtn(
            size: BtnSize.sm,
            onPressed: () => b.answerOffer('dismiss'),
            child: const Text('Not now'),
          ),
          SBtn(
            kind: BtnKind.primary,
            size: BtnSize.sm,
            onPressed: () => b.answerOffer('save'),
            child: const Text('Save'),
          ),
        ],
      ),
      _ when s.popup != null => _Line(
        icon: Icons.block_rounded,
        title: 'Pop-up blocked',
        detail: s.popup!.url,
        actions: [
          SBtn(
            kind: BtnKind.plain,
            size: BtnSize.sm,
            onPressed: b.dismissPopup,
            child: const Text('Close'),
          ),
          SBtn(size: BtnSize.sm, onPressed: b.openPopup, child: const Text('Open it')),
        ],
      ),
      _ when tab?.logins != null => _Line(
        icon: Icons.key_rounded,
        title: tab!.logins!.users.length == 1
            ? 'Sign in as ${tab.logins!.users.single.isEmpty ? 'your saved sign-in' : tab.logins!.users.single}'
            : '${tab.logins!.users.length} saved sign-ins for this site',
        actions: [
          SBtn(
            kind: BtnKind.plain,
            size: BtnSize.sm,
            onPressed: b.dismissLogins,
            child: const Text('Not now'),
          ),
          SBtn(
            size: BtnSize.sm,
            onPressed: () async {
              final users = tab.logins!.users;
              final user = users.length == 1
                  ? users.single
                  : await showActionSheet<String>(
                      context,
                      title: hostOf(tab.logins!.origin),
                      items: [
                        for (final u in users) SheetItem(u, u, icon: Icons.person_outline_rounded),
                      ],
                    );
              if (user != null) b.fill(user);
            },
            child: Text(tab.logins!.users.length == 1 ? 'Fill' : 'Choose'),
          ),
        ],
      ),
      _ => null,
    };
    final wait = s.relinking;
    if (body == null && wait == null) return const SizedBox.shrink();
    return Container(
      decoration: BoxDecoration(
        color: c.bg1,
        border: Border(top: BorderSide(color: c.lineHi)),
        boxShadow: const [
          BoxShadow(color: Color(0x66000000), blurRadius: 16, offset: Offset(0, -4)),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: body == null
          ? _Line(
              icon: Icons.link_rounded,
              iconColor: c.amber,
              title: 'Get a new link for ${wait!.name}',
              detail:
                  wait.error ??
                  'Start its download again on the page. Shinsoku carries on from where it stopped.',
              actions: [
                SBtn(
                  kind: BtnKind.plain,
                  size: BtnSize.sm,
                  onPressed: b.stopRelinking,
                  child: const Text('Stop waiting'),
                ),
              ],
            )
          : wait == null
          ? body
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.link_rounded, size: 18, color: c.amber),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        wait.error ?? 'Waiting for a new link for ${wait.name}',
                        style: c.text.uiSm(color: wait.error == null ? c.mid : c.amber),
                        maxLines: wait.error == null ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    SIconBtn(
                      icon: Icons.close_rounded,
                      size: 44,
                      tooltip: 'Stop waiting',
                      onPressed: b.stopRelinking,
                    ),
                  ],
                ),
                Container(height: 1, margin: const EdgeInsets.only(bottom: 12), color: c.line),
                body,
              ],
            ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({
    required this.icon,
    required this.title,
    this.detail,
    this.mono = false,
    this.iconColor,
    required this.actions,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final bool mono;
  final Color? iconColor;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 18, color: iconColor ?? c.mid),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: c.text.uiMd(), maxLines: 2, overflow: TextOverflow.ellipsis),
              if (detail != null && detail!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  detail!,
                  style: mono ? c.text.monoSm(color: c.low) : c.text.uiSm(color: c.low),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ],
    );
    // sideways there's width to spare and no height: the buttons go beside it
    if (!isCompact(context)) {
      return Row(
        children: [
          Expanded(child: text),
          const SizedBox(width: 16),
          Row(spacing: 6, children: actions),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        text,
        const SizedBox(height: 8),
        Wrap(alignment: WrapAlignment.end, spacing: 6, children: actions),
      ],
    );
  }
}

/// Find on the page: what to find, how many there are, and the next one.
class _FindBar extends ConsumerStatefulWidget {
  const _FindBar();

  @override
  ConsumerState<_FindBar> createState() => _FindBarState();
}

class _FindBarState extends ConsumerState<_FindBar> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final b = ref.read(browserProvider.notifier);
    final found = ref.watch(browserProvider.select((s) => s.found));
    return Row(
      children: [
        Expanded(
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: c.input,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: c.line),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    autofocus: true,
                    style: c.text.uiBase(),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Find on page',
                      hintStyle: c.text.uiBase(color: c.low),
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    onChanged: b.find,
                    onSubmitted: (_) => b.findNext(),
                  ),
                ),
                if (found != null && _ctrl.text.isNotEmpty)
                  Text(
                    '${found.at} / ${found.count}',
                    style: c.text.monoSm(color: found.count == 0 ? c.amber : c.mid),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 4),
        SIconBtn(
          icon: Icons.keyboard_arrow_up_rounded,
          size: 44,
          tooltip: 'Previous',
          onPressed: () => b.findNext(forward: false),
        ),
        SIconBtn(
          icon: Icons.keyboard_arrow_down_rounded,
          size: 44,
          tooltip: 'Next',
          onPressed: b.findNext,
        ),
        SIconBtn(icon: Icons.close_rounded, size: 44, tooltip: 'Close', onPressed: b.stopFind),
      ],
    );
  }
}
