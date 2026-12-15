import 'package:material_ui/material_ui.dart';
import 'colors.dart';

/// Body text is the system's own font (Segoe UI Variable on Windows 11, Segoe
/// UI before it, Roboto on Android, the desktop's sans on Linux). Headings and
/// the wordmark use bundled Space Grotesk; figures use bundled JetBrains Mono.
/// See docs/design.md.
const String _ui = 'Segoe UI Variable Text';
const List<String> _uiFallback = ['Segoe UI', 'Roboto', 'Noto Sans', 'Cantarell', 'DejaVu Sans'];
const String _head = 'SpaceGrotesk';
const String _mono = 'JetBrainsMono';

/// Public aliases so other widgets/themes reference the families without
/// re-typing the magic strings.
const String kFontUi = _ui;
const List<String> kFontUiFallback = _uiFallback;
const String kFontHead = _head;
const String kFontMono = _mono;

/// The type scale, coloured from a palette: `context.colors.text.uiBase()`.
class SText {
  const SText(this._c);

  final SColors _c;

  // ui scale: the system font
  TextStyle uiSm({Color? color}) => TextStyle(
    fontFamily: _ui,
    fontFamilyFallback: _uiFallback,
    fontSize: 12,
    color: color ?? _c.mid,
  );
  TextStyle uiBase({Color? color, FontWeight? weight}) => TextStyle(
    fontFamily: _ui,
    fontFamilyFallback: _uiFallback,
    fontSize: 13.5,
    color: color ?? _c.hi,
    fontWeight: weight,
  );
  TextStyle uiMd({Color? color, FontWeight? weight}) => TextStyle(
    fontFamily: _ui,
    fontFamilyFallback: _uiFallback,
    fontSize: 14.5,
    color: color ?? _c.hi,
    fontWeight: weight ?? FontWeight.w500,
  );

  /// A small label over a field or a group, in sentence case.
  TextStyle fieldLabel({Color? color}) => TextStyle(
    fontFamily: _ui,
    fontFamilyFallback: _uiFallback,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    color: color ?? _c.mid,
  );

  /// The few capitalised labels left: sidebar sections such as LIBRARY.
  TextStyle section({Color? color}) => TextStyle(
    fontFamily: _ui,
    fontFamilyFallback: _uiFallback,
    fontSize: 10.5,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.12 * 10.5,
    color: color ?? _c.low,
  );

  // headings: Space Grotesk
  TextStyle head({double size = 15, Color? color, FontWeight? weight}) => TextStyle(
    fontFamily: _head,
    fontSize: size,
    color: color ?? _c.hi,
    fontWeight: weight ?? FontWeight.w600,
    letterSpacing: -0.01 * size,
  );
  TextStyle uiLg({Color? color, FontWeight? weight}) =>
      head(size: 18, color: color, weight: weight);
  TextStyle uiXl({Color? color, FontWeight? weight}) =>
      head(size: 21, color: color, weight: weight);

  // mono scale
  TextStyle monoXs({Color? color}) =>
      TextStyle(fontFamily: _mono, fontSize: 10, color: color ?? _c.low, letterSpacing: 0.12 * 10);
  TextStyle monoSm({Color? color}) =>
      TextStyle(fontFamily: _mono, fontSize: 11.5, color: color ?? _c.low);
  TextStyle monoBase({Color? color, FontWeight? weight}) =>
      TextStyle(fontFamily: _mono, fontSize: 12.5, color: color ?? _c.hi, fontWeight: weight);
  TextStyle monoMd({Color? color, FontWeight? weight}) =>
      TextStyle(fontFamily: _mono, fontSize: 14, color: color ?? _c.hi, fontWeight: weight);
  TextStyle monoLg({Color? color, FontWeight? weight}) => TextStyle(
    fontFamily: _mono,
    fontSize: 19,
    color: color ?? _c.hi,
    fontWeight: weight ?? FontWeight.w600,
    letterSpacing: -0.02 * 19,
  );
  TextStyle monoXl({Color? color, FontWeight? weight}) => TextStyle(
    fontFamily: _mono,
    fontSize: 38,
    color: color ?? _c.hi,
    fontWeight: weight ?? FontWeight.w600,
    letterSpacing: -0.02 * 38,
  );
  TextStyle monoHero({Color? color}) => TextStyle(
    fontFamily: _mono,
    fontSize: 44,
    color: color ?? _c.hi,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.02 * 44,
  );

  TextStyle label({Color? color}) => section(color: color);
}

extension SColorsText on SColors {
  SText get text => SText(this);
}
