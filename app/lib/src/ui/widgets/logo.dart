import 'package:material_ui/material_ui.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

/// The mark (a bolt on the accent gradient, as on the app icon) and the
/// wordmark beside it.
class ShinsokuLogo extends StatelessWidget {
  const ShinsokuLogo({super.key, this.size = 24, this.showWordmark = true, this.color});

  final double size;
  final bool showWordmark;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            gradient: c.accentGradient,
            borderRadius: BorderRadius.circular(size * 0.29),
          ),
          alignment: Alignment.center,
          child: Icon(Icons.bolt_rounded, size: size * 0.7, color: c.accentInk),
        ),
        if (showWordmark) ...[
          SizedBox(width: size * 0.42),
          Text(
            'Shinsoku',
            style: c.text.head(size: size * 0.66, color: color ?? c.hi).copyWith(height: 1),
          ),
        ],
      ],
    );
  }
}
