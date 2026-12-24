// SPDX-License-Identifier: MPL-2.0
//
// The status and navigation bars of an Android phone or tablet (BUG-276).
// Android 15 draws every app under them; before it Flutter keeps a 25 %
// black strip under the clock, with a hard edge across the art, and a black
// strip below the tabs. The app dims the art under the clock itself
// (BUG-122) and its pages already keep clear of both bars, so it asks for
// the same on every version: draw under the bars, bars without a colour,
// light icons (the app is always dark). Behind three buttons instead of the
// gesture line it puts a dark shade of its own: Android's is light grey.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Draws [child] under Android's system bars; elsewhere [child] as is.
class AndroidSystemBars extends StatefulWidget {
  const AndroidSystemBars({
    super.key,
    this.enabled = true,
    required this.child,
  });

  /// False on a TV: no bars there.
  final bool enabled;
  final Widget child;

  static const style = SystemUiOverlayStyle(
    statusBarColor: Color(0x00000000), // color-ignore: system bar
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Color(0x00000000), // color-ignore: system bar
    systemNavigationBarIconBrightness: Brightness.light,
    systemNavigationBarContrastEnforced: false,
  );

  /// [style] with a dark shade behind the three buttons.
  static final buttonsStyle = style.copyWith(
    systemNavigationBarColor: const Color(
      0xB3000000,
    ), // color-ignore: system bar
  );

  /// The gesture line takes 16–32 dp at the bottom, the buttons 48.
  static const buttonsHeight = 40.0;

  @override
  State<AndroidSystemBars> createState() => _AndroidSystemBarsState();
}

class _AndroidSystemBarsState extends State<AndroidSystemBars> {
  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    if (_android && widget.enabled) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
  }

  // The tree is the same in TV mode, which the user turns on and off while
  // the app runs: another tree would lose the open section. With no bars on a
  // TV the style changes nothing there.
  @override
  Widget build(BuildContext context) => _android
      ? AnnotatedRegion<SystemUiOverlayStyle>(
          value:
              MediaQuery.viewPaddingOf(context).bottom >=
                  AndroidSystemBars.buttonsHeight
              ? AndroidSystemBars.buttonsStyle
              : AndroidSystemBars.style,
          child: widget.child,
        )
      : widget.child;
}
