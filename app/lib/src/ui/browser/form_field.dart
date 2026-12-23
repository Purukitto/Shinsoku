import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

/// A one-line text field in its own box, for the browser's forms.
class BoxedField extends StatelessWidget {
  const BoxedField({
    super.key,
    required this.controller,
    required this.hint,
    this.onChanged,
    this.onSubmitted,
    this.mono = true,
    this.obscure = false,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// For addresses: in the mono font, with the keyboard for them.
  final bool mono;

  /// Hides what's typed.
  final bool obscure;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = mono ? c.text.monoSm(color: c.hi) : c.text.uiBase();
    return Container(
      decoration: BoxDecoration(
        color: c.input,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line),
      ),
      child: TextField(
        controller: controller,
        style: style,
        maxLines: 1,
        obscureText: obscure,
        autofocus: autofocus,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: mono ? TextInputType.url : TextInputType.text,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: style.copyWith(color: c.low),
          border: InputBorder.none,
          isDense: true,
          // part of the field, so a tap anywhere in the box lands in it
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
        ),
        onChanged: onChanged,
        onSubmitted: onSubmitted,
      ),
    );
  }
}
