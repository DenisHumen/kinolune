// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

const windowControlsChannel = MethodChannel('app.kinolune/window_controls');

/// UI-081: room for the buttons of an iPad window.
///
/// Under the windowing of iPadOS 26 the system draws the close and resize
/// buttons over the top corner of the app. They are not in the safe area, the
/// only thing the engine tells Dart, so a header or the player's Back would
/// lie under them. The runner (ios/Runner/WindowControls.swift) says how far
/// down they reach, and under this widget that is the top padding of the
/// screen, which every page keeps free already. Elsewhere, and in a window
/// that fills the screen, nothing changes.
class WindowControlsPadding extends StatefulWidget {
  const WindowControlsPadding({super.key, required this.child, this.supported});

  final Widget child;

  /// Defaults to iOS; tests set it.
  final bool? supported;

  @override
  State<WindowControlsPadding> createState() => _WindowControlsPaddingState();
}

class _WindowControlsPaddingState extends State<WindowControlsPadding> {
  double _top = 0;

  late final bool _supported = widget.supported ?? (!kIsWeb && Platform.isIOS);

  @override
  void initState() {
    super.initState();
    if (_supported) unawaited(_start());
  }

  Future<void> _start() async {
    windowControlsChannel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _set(call.arguments);
    });
    try {
      _set(await windowControlsChannel.invokeMethod<Object?>('get'));
    } on MissingPluginException {
      // An older runner: the safe area only.
    } on PlatformException catch (e) {
      debugPrint('window controls: $e');
    }
  }

  void _set(Object? value) {
    if (!mounted || value is! num || value.toDouble() == _top) return;
    setState(() => _top = value.toDouble());
  }

  @override
  void dispose() {
    if (_supported) windowControlsChannel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_supported) return widget.child;
    final data = MediaQuery.of(context);
    EdgeInsets below(EdgeInsets p) => p.copyWith(top: math.max(p.top, _top));
    return MediaQuery(
      data: data.copyWith(
        padding: below(data.padding),
        viewPadding: below(data.viewPadding),
      ),
      child: widget.child,
    );
  }
}
