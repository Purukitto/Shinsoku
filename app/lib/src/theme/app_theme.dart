import 'package:material_ui/material_ui.dart';
import 'colors.dart';
import 'text_styles.dart';

abstract final class AppTheme {
  static ThemeData light(SAccent accent) => _build(SColors.light(accent), Brightness.light);

  static ThemeData dark(SAccent accent, {bool pureBlack = false}) =>
      _build(SColors.dark(accent, pureBlack: pureBlack), Brightness.dark);

  static ThemeData _build(SColors c, Brightness brightness) => ThemeData(
    brightness: brightness,
    scaffoldBackgroundColor: c.bg0,
    fontFamily: kFontUi,
    fontFamilyFallback: kFontUiFallback,
    colorScheme: ColorScheme(
      brightness: brightness,
      surface: c.bg0,
      surfaceContainerHighest: c.bg3,
      primary: c.accentStart,
      onPrimary: c.accentInk,
      secondary: c.accent,
      onSecondary: c.accentInk,
      tertiary: c.accentEnd,
      error: c.danger,
      onError: c.bg0,
      onSurface: c.hi,
      outline: c.line,
    ),
    textTheme: ThemeData(brightness: brightness).textTheme
        .apply(fontFamily: kFontUi, fontFamilyFallback: kFontUiFallback)
        .copyWith(
          bodyMedium: TextStyle(
            fontFamily: kFontUi,
            fontFamilyFallback: kFontUiFallback,
            color: c.mid,
          ),
        ),
    dividerColor: c.line,
    dividerTheme: DividerThemeData(color: c.line, thickness: 1, space: 0),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(c.bg4),
      radius: const Radius.circular(8),
      thickness: WidgetStateProperty.all(4),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: c.bg3,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.lineHi),
      ),
      textStyle: c.text.uiSm(color: c.hi),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      waitDuration: const Duration(milliseconds: 500),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.bg3,
      contentTextStyle: c.text.uiBase(color: c.hi),
      // unset, Material draws these in the ink meant for the accent fill,
      // which can't be read on a dark panel
      actionTextColor: c.hi,
      actionBackgroundColor: c.bg4,
      closeIconColor: c.mid,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.lineHi),
      ),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
    extensions: [c],
  );
}
