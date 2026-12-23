import 'package:material_ui/material_ui.dart';
import '../../platform.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

/// One line of a [showSMenu] menu.
class SMenuItem<T> {
  const SMenuItem(
    this.value,
    this.label, {
    this.icon,
    this.color,
    this.checked = false,
    this.trailing,
    this.enabled = true,
  });

  final T value;
  final String label;
  final IconData? icon;

  /// Text and icon colour; the danger colour for a destructive choice.
  final Color? color;

  /// Marks the current choice in a list of options.
  final bool checked;

  /// Small text at the end of the line, such as a count.
  final String? trailing;

  /// Greyed out and not pickable, when there is nothing for it to act on.
  final bool enabled;
}

/// Opens a menu of [items] under the widget [anchor] belongs to, and returns
/// what was picked. A null item draws a divider.
Future<T?> showSMenu<T>(BuildContext anchor, List<SMenuItem<T>?> items) {
  final c = anchor.colors;
  final box = anchor.findRenderObject()! as RenderBox;
  final overlay = Overlay.of(anchor).context.findRenderObject()! as RenderBox;
  final at = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
  final marks = items.any((i) => i?.checked ?? false);
  return showMenu<T>(
    context: anchor,
    position: RelativeRect.fromRect(at & box.size, Offset.zero & overlay.size),
    color: c.bg2,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(color: c.lineHi),
    ),
    items: [
      for (final i in items)
        if (i == null)
          const PopupMenuDivider(height: 8)
        else
          PopupMenuItem<T>(
            value: i.value,
            height: isTouch(anchor) ? touchTarget : 36,
            enabled: i.enabled,
            child: Opacity(
              opacity: i.enabled ? 1 : 0.45,
              child: Row(
                children: [
                  if (marks) ...[
                    SizedBox(
                      width: 16,
                      child: i.checked
                          ? Icon(Icons.check_rounded, size: 15, color: c.accent)
                          : null,
                    ),
                    const SizedBox(width: 10),
                  ],
                  if (i.icon != null) ...[
                    Icon(i.icon, size: 16, color: i.color ?? c.mid),
                    const SizedBox(width: 10),
                  ],
                  Text(
                    i.label,
                    style: c.text.uiBase(color: i.color ?? c.hi).copyWith(fontSize: 13),
                  ),
                  if (i.trailing != null) ...[
                    const SizedBox(width: 18),
                    const Spacer(),
                    Text(i.trailing!, style: c.text.monoSm(color: c.low)),
                  ],
                ],
              ),
            ),
          ),
    ],
  );
}
