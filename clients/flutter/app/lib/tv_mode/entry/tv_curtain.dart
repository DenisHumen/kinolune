// SPDX-License-Identifier: MPL-2.0
//
// The way into the TV mode and out of it (DSN-063, docs/design/tv-mode.md
// 7.1, 7.2): the picture melts into a soft light, under it the window and the
// layout change, then the new page comes out of the light. The lamp of the
// room never goes out, and nobody sees the layout jump.
//
// A film is not covered: it fills the window already and must not blink.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent, PaMotion;

import '../../integration/player.dart' show PlayerScreen;
import '../parts/tv_parts.dart' show TvColours;
import '../tv_mode.dart';

class TvCurtain extends StatefulWidget {
  const TvCurtain({super.key, required this.mode, required this.child});

  final TvMode mode;

  /// The whole app, in both of its layouts.
  final Widget child;

  static const into = Duration(milliseconds: 280);
  static const out = Duration(milliseconds: 180);
  static const picture = Duration(milliseconds: 600);
  static const pictureInWindow = Duration(milliseconds: 340);
  static const calm = Duration(milliseconds: 200);

  /// A black screen for longer than this has the crescent in it.
  static const moonAfter = Duration(milliseconds: 400);

  /// The window that has not answered by now does not keep the person.
  static const longest = Duration(seconds: 2);

  /// How strong the melted picture is.
  static const light = .18;

  @override
  State<TvCurtain> createState() => TvCurtainState();
}

class TvCurtainState extends State<TvCurtain>
    with SingleTickerProviderStateMixin {
  final _page = GlobalKey();
  late final _dark = AnimationController(
    vsync: this,
    // «Reduce motion» has times of its own here: the change stays hidden.
    animationBehavior: AnimationBehavior.preserve,
  );

  /// The page, a few points wide: what is left of it is its light.
  ui.Image? _melted;
  bool _closed = false, _moon = false;
  Timer? _moonLater;

  @override
  void initState() {
    super.initState();
    widget.mode.curtain = _change;
  }

  @override
  void didUpdateWidget(TvCurtain oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.mode, widget.mode)) return;
    if (oldWidget.mode.curtain == _change) oldWidget.mode.curtain = null;
    widget.mode.curtain = _change;
  }

  @override
  void dispose() {
    if (widget.mode.curtain == _change) widget.mode.curtain = null;
    _moonLater?.cancel();
    _dark.dispose();
    _melted?.dispose();
    super.dispose();
  }

  ui.Image? _melt() {
    final page = _page.currentContext?.findRenderObject();
    if (page is! RenderRepaintBoundary || page.size.isEmpty) return null;
    try {
      return page.toImageSync(pixelRatio: 32 / page.size.longestSide);
    } catch (e) {
      // Nothing is painted yet: the light is neutral then.
      debugPrint('TV mode: no picture for the curtain: $e');
      return null;
    }
  }

  Future<void> _change(Future<void> Function() change) async {
    if (!mounted || PlayerScreen.anyOpen.value) return change();
    final calm = PaMotion.of(context).reduceMotion;
    final entering = !widget.mode.on;
    setState(() {
      _melted?.dispose();
      _melted = _melt();
      _closed = true;
    });
    await _go(
      1,
      calm
          ? TvCurtain.calm
          : entering
          ? TvCurtain.into
          : TvCurtain.out,
    );
    if (mounted) {
      _moonLater = Timer(TvCurtain.moonAfter, () {
        if (mounted) setState(() => _moon = true);
      });
    }
    // The change comes in any case, also when the curtain is gone.
    try {
      await change().timeout(TvCurtain.longest);
    } on TimeoutException {
      debugPrint('TV mode: the window did not answer');
    }
    await _still();
    _moonLater?.cancel();
    if (!mounted) return;
    await _go(
      0,
      calm
          ? TvCurtain.calm
          : entering
          ? TvCurtain.picture
          : TvCurtain.pictureInWindow,
    );
    if (!mounted) return;
    setState(() {
      _closed = _moon = false;
      _melted?.dispose();
      _melted = null;
    });
  }

  Future<void> _go(double to, Duration duration) async {
    if (!mounted) return;
    try {
      await _dark
          .animateTo(
            to,
            duration: duration,
            curve: to == 1 ? Curves.easeInOutCubic : Curves.easeOutCubic,
          )
          .orCancel;
    } on TickerCanceled {
      // Gone with the app.
    }
  }

  /// The system tells the new size after it has said «done»: waits until it
  /// is the same for some frames.
  Future<void> _still() async {
    Size? last;
    var same = 0;
    for (var i = 0; i < 24 && same < 3 && mounted; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final now = View.of(context).physicalSize;
      same = now == last ? same + 1 : 0;
      last = now;
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    textDirection: TextDirection.ltr,
    children: [
      RepaintBoundary(key: _page, child: widget.child),
      if (_closed)
        ExcludeSemantics(
          key: const ValueKey('tv-curtain'),
          child: AbsorbPointer(
            child: FadeTransition(
              opacity: _dark,
              child: ColoredBox(
                color: TvColours.room,
                child: Stack(
                  fit: StackFit.expand,
                  textDirection: TextDirection.ltr,
                  children: [
                    if (_melted case final image?)
                      Opacity(
                        opacity: TvCurtain.light,
                        child: ImageFiltered(
                          imageFilter: ui.ImageFilter.blur(
                            sigmaX: 48,
                            sigmaY: 48,
                            tileMode: TileMode.clamp,
                          ),
                          child: RawImage(
                            image: image,
                            fit: BoxFit.fill,
                            filterQuality: FilterQuality.medium,
                          ),
                        ),
                      ),
                    if (_moon)
                      const Center(
                        key: ValueKey('tv-curtain-moon'),
                        child: PaCrescent(size: 128),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
    ],
  );
}
