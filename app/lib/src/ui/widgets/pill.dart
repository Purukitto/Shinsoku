import 'package:material_ui/material_ui.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

enum PillTone { defaultTone, volt, amber, mint, danger }

/// A small rounded label, in sentence case. Colour only when it means
/// something: running (volt), waiting or attention (amber), done (mint),
/// failed (danger).
class Pill extends StatelessWidget {
  const Pill({super.key, required this.child, this.tone = PillTone.defaultTone, this.dot = false});

  final Widget child;
  final PillTone tone;

  /// A small dot in the pill's colour before the label.
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final fg = switch (tone) {
      PillTone.volt => c.accentStart,
      PillTone.amber => c.amber,
      PillTone.mint => c.mint,
      PillTone.danger => c.danger,
      _ => c.soft,
    };
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 9),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: DefaultTextStyle(
        style: c.text.uiSm(color: fg).copyWith(fontWeight: FontWeight.w500),
        child: IconTheme(
          data: IconThemeData(color: fg, size: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
              ],
              child,
            ],
          ),
        ),
      ),
    );
  }
}
