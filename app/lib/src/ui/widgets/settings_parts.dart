import 'package:material_ui/material_ui.dart';

import '../../platform.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';
import 's_toggle.dart';

/// A group of settings: a flat panel with an icon and a title.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.icon, required this.title, required this.children});

  final IconData icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: c.bg1,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 14),
            child: Row(
              children: [
                Icon(icon, size: 16, color: c.mid),
                const SizedBox(width: 10),
                Text(title, style: c.text.head(size: 15)),
              ],
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}

/// One setting: its name, a line on what it does, and its control. On a phone
/// a toggle stays beside its name and wider controls go below it.
class SettingsRow extends StatelessWidget {
  const SettingsRow(
    this.title, {
    super.key,
    this.desc,
    this.descStyle,
    this.child,
    this.first = false,
    this.inline = false,
    this.note,
  });

  final String title;
  final String? desc;
  final TextStyle? descStyle;
  final Widget? child;

  /// The card's first row has no line above it.
  final bool first;

  /// A small control (a chevron, say) that stays beside the name on a phone,
  /// as a toggle does.
  final bool inline;

  /// A line in the body font under [desc], when [desc] is a path.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final child = this.child;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: c.text.uiMd().copyWith(fontWeight: FontWeight.w500, fontSize: 14)),
        if (desc != null) ...[
          const SizedBox(height: 3),
          Text(desc!, style: descStyle ?? c.text.uiBase(color: c.mid).copyWith(fontSize: 12.5)),
        ],
        if (note != null) ...[
          const SizedBox(height: 3),
          Text(note!, style: c.text.uiBase(color: c.mid).copyWith(fontSize: 12.5)),
        ],
      ],
    );
    final compact = isCompact(context);
    return Container(
      // the line above runs the card's width, whatever the row holds
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: first
          ? null
          : BoxDecoration(
              border: Border(top: BorderSide(color: c.line)),
            ),
      child: child == null
          ? text
          : compact && child is! SToggle && !inline
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [text, const SizedBox(height: 14), child],
            )
          : Row(
              children: [
                Expanded(child: text),
                SizedBox(width: compact ? 16 : 24),
                if (compact)
                  child
                else
                  SizedBox(
                    width: 230,
                    child: Align(alignment: Alignment.centerRight, child: child),
                  ),
              ],
            ),
    );
  }
}
