import 'package:material_ui/material_ui.dart';
import '../../platform.dart';
import '../../theme/colors.dart';
import '../../theme/text_styles.dart';

enum BtnKind { primary, solid, ghost, plain, danger }

enum BtnSize { sm, md }

class SBtn extends StatefulWidget {
  const SBtn({
    super.key,
    required this.child,
    this.onPressed,
    this.kind = BtnKind.ghost,
    this.size = BtnSize.md,
    this.icon,
    this.disabled = false,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final BtnKind kind;
  final BtnSize size;
  final IconData? icon;
  final bool disabled;

  @override
  State<SBtn> createState() => _SBtnState();
}

class _SBtnState extends State<SBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final sm = widget.size == BtnSize.sm;
    final touch = isTouch(context);
    final h = sm ? (touch ? 36.0 : 32.0) : (touch ? 44.0 : 36.0);
    final reach = EdgeInsets.symmetric(vertical: touchPad(context, h));
    final least = BoxConstraints(minWidth: touch ? touchTarget : 0);
    final fontSize = sm ? 13.0 : 13.5;
    final iconSize = sm ? 14.0 : 16.0;
    final radius = BorderRadius.circular(sm ? 6 : 8);
    final pad = sm
        ? const EdgeInsets.symmetric(horizontal: 11)
        : const EdgeInsets.symmetric(horizontal: 14);

    // shrinks rather than overflows a narrow phone, or with large text
    Widget content = FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (widget.icon != null) ...[Icon(widget.icon, size: iconSize), const SizedBox(width: 7)],
          DefaultTextStyle(
            // on the accent gradient only its ink reads at 4.5:1
            style: widget.kind == BtnKind.primary
                ? c.text
                      .uiBase(color: c.accentInk)
                      .copyWith(fontSize: fontSize, fontWeight: FontWeight.w600)
                : c.text.uiBase().copyWith(fontSize: fontSize),
            child: widget.child,
          ),
        ],
      ),
    );

    if (widget.kind == BtnKind.primary) {
      return Opacity(
        opacity: widget.disabled ? 0.4 : (_hovered ? 0.9 : 1.0),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.disabled ? null : widget.onPressed,
            child: Padding(
              padding: reach,
              child: Container(
                height: h,
                constraints: least,
                padding: pad,
                decoration: BoxDecoration(gradient: c.accentGradient, borderRadius: radius),
                child: IconTheme(
                  data: IconThemeData(color: c.accentInk),
                  child: content,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final (bg, fg, border) = switch (widget.kind) {
      BtnKind.solid => (c.bg3, c.hi, c.lineHi),
      BtnKind.danger => (Colors.transparent, c.danger, c.danger.withValues(alpha: 0.3)),
      BtnKind.plain => (Colors.transparent, c.soft, Colors.transparent),
      _ => (Colors.transparent, c.soft, c.lineHi),
    };
    final hoverBg = widget.kind == BtnKind.solid ? c.bg4 : c.bg2;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.disabled ? null : widget.onPressed,
        child: Padding(
          padding: reach,
          child: Opacity(
            opacity: widget.disabled ? 0.4 : 1.0,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              height: h,
              constraints: least,
              padding: pad,
              decoration: BoxDecoration(
                color: _hovered && !widget.disabled ? hoverBg : bg,
                borderRadius: radius,
                border: Border.all(color: border),
              ),
              child: DefaultTextStyle(
                style: c.text.uiBase(color: _hovered ? c.hi : fg).copyWith(fontSize: fontSize),
                child: IconTheme(
                  data: IconThemeData(color: _hovered ? c.hi : fg),
                  child: content,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SIconBtn extends StatefulWidget {
  const SIconBtn({
    super.key,
    required this.icon,
    this.onPressed,
    this.size = 34,
    this.active = false,
    this.color,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final bool active;
  final Color? color;
  final String? tooltip;

  @override
  State<SIconBtn> createState() => _SIconBtnState();
}

class _SIconBtnState extends State<SIconBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final iconSize = widget.size > 36 ? 18.0 : 16.0;
    final enabled = widget.onPressed != null;
    final fg = !enabled
        ? c.faint
        : _hovered || widget.active
        ? c.hi
        : (widget.color ?? c.mid);

    Widget btn = MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Padding(
          padding: EdgeInsets.all(touchPad(context, widget.size)),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              color: (_hovered && widget.onPressed != null) || widget.active
                  ? c.bg3
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: widget.active ? c.lineHi : Colors.transparent, width: 1),
            ),
            child: Icon(widget.icon, size: iconSize, color: fg),
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      return Tooltip(message: widget.tooltip!, child: btn);
    }
    return btn;
  }
}
