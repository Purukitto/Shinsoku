import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

/// The keys of [shortcut], as they are written on a keyboard: Ctrl, Shift,
/// Alt, then the key itself.
List<String> keysOf(SingleActivator shortcut) => [
  if (shortcut.control) 'Ctrl',
  if (shortcut.shift) 'Shift',
  if (shortcut.alt) 'Alt',
  switch (shortcut.trigger) {
    LogicalKeyboardKey.enter => 'Enter',
    LogicalKeyboardKey.delete => 'Del',
    LogicalKeyboardKey.escape => 'Esc',
    LogicalKeyboardKey.arrowUp => '↑',
    LogicalKeyboardKey.arrowDown => '↓',
    final key => key.keyLabel.toUpperCase(),
  },
];

/// Keys in small outlined caps, side by side: what presses a button or runs
/// an action.
class KeyCaps extends StatelessWidget {
  const KeyCaps(this.keys, {super.key});

  KeyCaps.of(SingleActivator shortcut, {Key? key}) : this(keysOf(shortcut), key: key);

  final List<String> keys;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 3,
      children: [
        for (final k in keys)
          Container(
            height: 18,
            constraints: const BoxConstraints(minWidth: 18),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 5),
            decoration: BoxDecoration(
              color: c.bg2,
              border: Border.all(color: c.lineHi),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(k, style: c.text.monoSm(color: c.mid).copyWith(fontSize: 10.5)),
          ),
      ],
    );
  }
}
