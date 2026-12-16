import 'package:material_ui/material_ui.dart';
import '../../../theme/colors.dart';
import '../../../theme/text_styles.dart';
import '../../widgets/s_btn.dart';

class EmptyScreen extends StatelessWidget {
  const EmptyScreen({super.key, required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: 420,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: c.bg1,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: c.line),
            ),
            child: Icon(Icons.bolt_rounded, size: 30, color: c.accent),
          ),
          const SizedBox(height: 20),
          Text('Nothing downloading', style: c.text.head(size: 19)),
          const SizedBox(height: 8),
          SizedBox(
            width: 360,
            child: Text(
              'Paste a link, or copy one anywhere, and Shinsoku catches it and '
              'downloads it at full speed.',
              textAlign: TextAlign.center,
              style: c.text.uiBase(color: c.mid).copyWith(height: 1.5),
            ),
          ),
          const SizedBox(height: 22),
          SBtn(
            kind: BtnKind.primary,
            icon: Icons.add_rounded,
            onPressed: onAdd,
            child: const Text('Add a download'),
          ),
        ],
      ),
    );
  }
}
