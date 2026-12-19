import 'dart:io';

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
