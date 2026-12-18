import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../download_actions.dart';
import '../../widgets/key_caps.dart';

/// Ctrl K: every action for one download, over the right end of the status
/// bar, with its keys and a box that narrows them down. Arrow keys pick one,
/// Enter runs it, Esc closes the panel. [context] runs the action once the
/// panel has closed.
Future<void> showActionPanel(
  BuildContext context, {
  required String title,
  required List<DownloadAction?> actions,
}) async {
  final picked = await showDialog<DownloadAction>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.35),
    builder: (_) => _ActionPanel(title: title, actions: actions),
  );
  if (picked != null && context.mounted) picked.run(context);
}

class _ActionPanel extends StatefulWidget {
  const _ActionPanel({required this.title, required this.actions});

  final String title;
  final List<DownloadAction?> actions;

  @override
  State<_ActionPanel> createState() => _ActionPanelState();
}

class _ActionPanelState extends State<_ActionPanel> {
  final _query = TextEditingController();
  int _at = 0;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// The actions the box leaves, with the groups' dividers while it's empty.
  List<DownloadAction?> get _shown {
    final q = _query.text.trim().toLowerCase();
    if (q.isEmpty) {
      // no divider first, last or twice
      final out = <DownloadAction?>[];
      for (final a in widget.actions) {
        if (a == null && (out.isEmpty || out.last == null)) continue;
        out.add(a);
      }
      if (out.isNotEmpty && out.last == null) out.removeLast();
      return out;
    }
    return [
      for (final a in widget.actions.nonNulls)
        if (a.label.toLowerCase().contains(q)) a,
    ];
  }

  List<DownloadAction> get _picks => _shown.nonNulls.toList();

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final picks = _picks;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown when picks.isNotEmpty:
        setState(() => _at = (_at + 1) % picks.length);
      case LogicalKeyboardKey.arrowUp when picks.isNotEmpty:
        setState(() => _at = (_at - 1 + picks.length) % picks.length);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when picks.isNotEmpty:
        Navigator.pop(context, picks[_at.clamp(0, picks.length - 1)]);
      default:
        // an action's own keys work here too, until something is typed: then
        // Ctrl Del deletes a word, not the download
        if (_query.text.isNotEmpty) return KeyEventResult.ignored;
        for (final a in picks) {
          if (a.keys != null &&
              a.keys != enterKey &&
              a.keys!.accepts(e, HardwareKeyboard.instance)) {
            Navigator.pop(context, a);
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final shown = _shown;
    final picks = _picks;
    final at = picks.isEmpty ? -1 : _at.clamp(0, picks.length - 1);
    return Align(
      alignment: Alignment.bottomRight,
      child: Padding(
        padding: const EdgeInsets.only(right: 12, bottom: 34),
        child: Material(
          type: MaterialType.transparency,
          child: Container(
            width: 380,
            decoration: BoxDecoration(
              color: c.bg2,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.lineHi),
              boxShadow: const [
                BoxShadow(color: Color(0x8C000000), blurRadius: 40, offset: Offset(0, 14)),
              ],
            ),
            child: Focus(
              onKeyEvent: _onKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                    child: Text(
                      widget.title,
                      style: c.text.uiSm(color: c.low),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final a in shown)
                          if (a == null)
                            Container(
                              height: 1,
                              margin: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
                              color: c.line,
                            )
                          else
                            _row(c, a, picks.indexOf(a) == at, picks.indexOf(a)),
                        if (picks.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                            child: Text('No action by that name', style: c.text.uiSm(color: c.low)),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: c.line)),
                    ),
                    alignment: Alignment.centerLeft,
                    child: TextField(
                      controller: _query,
                      autofocus: true,
                      onChanged: (_) => setState(() => _at = 0),
                      style: c.text.uiBase(),
                      decoration: InputDecoration(
                        hintText: 'Search actions…',
                        hintStyle: c.text.uiBase(color: c.low),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(SColors c, DownloadAction a, bool on, int index) {
    final color = a.danger ? c.danger : c.hi;
    return MouseRegion(
      onEnter: (_) => setState(() => _at = index),
      child: GestureDetector(
        onTap: () => Navigator.pop(context, a),
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: on ? c.bg3 : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(a.icon, size: 16, color: a.danger ? c.danger : c.mid),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  a.label,
                  style: c.text.uiBase(color: color),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (a.keys != null) KeyCaps.of(a.keys!),
            ],
          ),
        ),
      ),
    );
  }
}
