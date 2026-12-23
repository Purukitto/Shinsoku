import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import 's_btn.dart';

/// Says [text] for a few seconds over the page, in place of what was being
/// said; with [undo], a way back from what was just done.
void say(BuildContext context, String text, {VoidCallback? undo}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        // a bar with an action would otherwise stay until it's dismissed
        persist: false,
        duration: Duration(seconds: undo == null ? 4 : 8),
        action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
      ),
    );
}

/// The panel every small dialog sits on: a title, what's in it, and its
/// buttons at the right.
class DialogPanel extends StatelessWidget {
  const DialogPanel({
    super.key,
    required this.title,
    this.children = const [],
    required this.actions,
  });

  final String title;
  final List<Widget> children;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Dialog(
      backgroundColor: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        decoration: BoxDecoration(
          color: c.bg1,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.lineHi),
          boxShadow: const [
            BoxShadow(color: Color(0x80000000), blurRadius: 40, offset: Offset(0, 16)),
          ],
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: c.text.uiLg()),
              ...children,
              const SizedBox(height: 18),
              Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: actions),
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks before something that can't be undone; true when [confirm] is tapped.
Future<bool> askFirst(
  BuildContext context, {
  required String title,
  required String text,
  required String confirm,
  String cancel = 'Cancel',
}) async =>
    await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.66),
      builder: (d) => DialogPanel(
        title: title,
        actions: [
          SBtn(kind: BtnKind.plain, onPressed: () => Navigator.pop(d, false), child: Text(cancel)),
          SBtn(kind: BtnKind.danger, onPressed: () => Navigator.pop(d, true), child: Text(confirm)),
        ],
        children: [
          const SizedBox(height: 8),
          Text(text, style: d.colors.text.uiBase(color: d.colors.mid)),
        ],
      ),
    ) ??
    false;

/// In place of a list with nothing in it yet: what goes here, and how.
class EmptyNote extends StatelessWidget {
  const EmptyNote({super.key, required this.icon, required this.title, required this.text});

  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Center(
      // as high as it needs in a sheet, in the middle of a page
      heightFactor: 1,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 16, 32, 72),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 28, color: c.low),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center, style: c.text.uiMd()),
            const SizedBox(height: 4),
            Text(
              text,
              textAlign: TextAlign.center,
              style: c.text.uiBase(color: c.mid),
            ),
          ],
        ),
      ),
    );
  }
}
