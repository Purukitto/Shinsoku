import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../platform.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

class SOption<T> {
  final T value;
  final String? label;
  final IconData? icon;
  const SOption({required this.value, this.label, this.icon});
}

class SSegmented<T> extends StatelessWidget {
  const SSegmented({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.full = false,
  });

  final List<SOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;
  final bool full;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final touch = isTouch(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(
        color: c.bg1,
        border: Border.all(color: c.lineHi),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: full ? MainAxisSize.max : MainAxisSize.min,
        children: options.map((o) {
          final sel = o.value == value;
          return GestureDetector(
            onTap: () => onChanged(o.value),
            behavior: HitTestBehavior.opaque,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              // the gap around it answers too
              margin: const EdgeInsets.symmetric(vertical: 3),
              constraints: touch
                  ? const BoxConstraints(minWidth: touchTarget, minHeight: touchTarget - 6)
                  : null,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
              decoration: BoxDecoration(
                color: sel ? c.bg3 : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (o.icon != null) ...[
                    Icon(o.icon!, size: 15, color: sel ? c.hi : c.mid),
                    if (o.label != null) const SizedBox(width: 6),
                  ],
                  if (o.label != null)
                    Text(
                      o.label!,
                      style: c.text
                          .uiBase(color: sel ? c.hi : c.mid)
                          .copyWith(fontWeight: FontWeight.w500, fontSize: 13),
                    ),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

/// A pill-shaped search field. Shows a clear button once something is typed;
/// Esc clears it too. [shortcut] names the keys that reach it, shown while it
/// is empty.
class SSearchInput extends StatefulWidget {
  const SSearchInput({
    super.key,
    this.placeholder = 'Search',
    this.controller,
    this.focusNode,
    this.onChanged,
    this.autofocus = false,
    this.width = 220,
    this.shortcut,
  });

  final String placeholder;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final bool autofocus;

  /// `double.infinity` fills the space it is given.
  final double width;
  final String? shortcut;

  @override
  State<SSearchInput> createState() => _SSearchInputState();
}

class _SSearchInputState extends State<SSearchInput> {
  TextEditingController? _own;

  TextEditingController get _ctrl => widget.controller ?? (_own ??= TextEditingController());

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_changed);
  }

  @override
  void didUpdateWidget(SSearchInput old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      (old.controller ?? _own)?.removeListener(_changed);
      _ctrl.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_changed);
    _own?.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  void _clear() {
    _ctrl.clear();
    widget.onChanged?.call('');
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      width: widget.width,
      height: isTouch(context) ? touchTarget : 34,
      child: Container(
        padding: const EdgeInsets.only(left: 14, right: 5),
        decoration: BoxDecoration(
          color: c.input,
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          children: [
            Icon(Icons.search_rounded, size: 16, color: c.low),
            const SizedBox(width: 9),
            Expanded(
              child: CallbackShortcuts(
                bindings: {const SingleActivator(LogicalKeyboardKey.escape): _clear},
                child: TextField(
                  controller: _ctrl,
                  focusNode: widget.focusNode,
                  autofocus: widget.autofocus,
                  onChanged: widget.onChanged,
                  style: c.text.uiBase().copyWith(fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: widget.placeholder,
                    hintStyle: c.text.uiBase(color: c.low).copyWith(fontSize: 13.5),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ),
            ),
            if (_ctrl.text.isNotEmpty)
              Semantics(
                button: true,
                label: 'Clear search',
                child: GestureDetector(
                  onTap: _clear,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: EdgeInsets.all(isTouch(context) ? 13 : 6),
                    child: Icon(Icons.close_rounded, size: 15, color: c.low),
                  ),
                ),
              )
            else if (widget.shortcut != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  border: Border.all(color: c.lineHi),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  widget.shortcut!,
                  style: c.text.monoSm(color: c.mid).copyWith(fontSize: 10.5),
                ),
              )
            else
              const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}
