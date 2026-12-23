import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Windows, Linux and macOS: a window, a tray and the browser extension. Phones
/// get the mobile shell instead.
final bool isDesktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;

/// Renders Android's own rows and tabs elsewhere, for tests and screenshots.
bool debugPretendAndroid = false;

/// Android, where the phone-only settings and the built-in browser are.
bool get isAndroid => Platform.isAndroid || debugPretendAndroid;

/// Below this width, screens stack into a single column.
const double compactWidth = 600;

bool isCompact(BuildContext context) => MediaQuery.sizeOf(context).width < compactWidth;

/// Fingers rather than a mouse, on a phone either way up: controls answer over
/// at least [touchTarget], however small they're drawn.
bool isTouch(BuildContext context) => isAndroid || isCompact(context);

const double touchTarget = 44;

/// What to add around a control drawn [size] so it answers over [touchTarget].
double touchPad(BuildContext context, double size) =>
    isTouch(context) ? math.max(0, (touchTarget - size) / 2) : 0;

/// [height] with room for its text of [fontSize] at the size the user reads at.
double heightFor(BuildContext context, double height, {double fontSize = 13, int lines = 1}) {
  final more = MediaQuery.textScalerOf(context).scale(fontSize) - fontSize;
  return height + math.max(0, more) * 1.4 * lines;
}
