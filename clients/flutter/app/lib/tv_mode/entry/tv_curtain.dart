// SPDX-License-Identifier: MPL-2.0
//
// The way into the TV mode and out of it (DSN-063, docs/design/tv-mode.md
// 7.1, 7.2): the picture melts into a soft light, under it the window and the
// layout change, then the new page comes out of the light. The lamp of the
// room never goes out, and nobody sees the layout jump.
//
// The first time on a screen the trial scene is drawn under it (DSN-062), so
// that a slow computer has its own materials before the page is seen.
//
// A film is not covered: it fills the window already and must not blink.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaCrescent, PaGlassMode, PaGlassSettings, PaMotion;

import '../../integration/player.dart' show PlayerScreen;
import '../parts/tv_parts.dart' show TvColours;
import '../tv_mode.dart';
import 'tv_trial.dart';

class TvCurtain extends StatefulWidget {
  const TvCurtain({
    super.key,
    required this.mode,
    this.trial = false,
    required this.child,
  });

  final TvMode mode;

  /// Tries this computer out. Off in tests: nothing times a frame there.
  final bool trial;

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
  bool _closed = false, _moon = false, _trying = false;
  Timer? _moonLater;

  @override
  void initState() {
    super.initState();
    widget.mode
      ..curtain = _change
      ..addListener(_opened);
    WidgetsBinding.instance.addPostFrameCallback((_) => _opened());
  }

  @override
  void didUpdateWidget(TvCurtain oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.mode, widget.mode)) return;
    if (oldWidget.mode.curtain == _change) oldWidget.mode.curtain = null;
    oldWidget.mode.removeListener(_opened);
    widget.mode
      ..curtain = _change
      ..addListener(_opened);
  }

  @override
  void dispose() {
    if (widget.mode.curtain == _change) widget.mode.curtain = null;
    widget.mode.removeListener(_opened);
    _moonLater?.cancel();
    _dark.dispose();
    _melted?.dispose();
    super.dispose();
  }

  static const _softWidth = 480.0, _softHeight = 270.0;

  /// The mode is on without a curtain: the app starts in it.
  void _opened() {
    final mode = widget.mode;
    if (!widget.trial || !mounted || _closed || !mode.on) return;
    if (PlayerScreen.anyOpen.value) return;
    // The screen is known with the first frame of the mode.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _closed || !mode.on || !mode.quality.untried) return;
      setState(() => _closed = _moon = true);
      _dark.value = 1;
      unawaited(
        _still().then((_) => _tryOut()).then((_) => _open(calm: false)),
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _tryOut() async {
    final quality = widget.mode.quality;
    if (!mounted || !widget.trial || !quality.untried) return;
    // There is no glass to time.
    if (PaGlassSettings.modeOf(context) == PaGlassMode.opaque) return;
    setState(() => _trying = true);
    await quality.tryOut();
    if (mounted) setState(() => _trying = false);
  }

  Future<void> _open({required bool calm, bool entering = true}) async {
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

  ui.Image? _melt() {
    final page = _page.currentContext?.findRenderObject();
    if (page is! RenderRepaintBoundary || page.size.isEmpty) return null;
    try {
      final small = page.toImageSync(pixelRatio: 32 / page.size.longestSide);
      // Softened once: a blur over the whole screen would be drawn with every
      // frame, and would be what the trial times.
      final recorder = ui.PictureRecorder();
      final box = const Offset(0, 0) & const Size(_softWidth, _softHeight);
      Canvas(recorder).drawImageRect(
        small,
        Offset.zero & Size(small.width * 1.0, small.height * 1.0),
        box,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: 48 * _softWidth / page.size.width,
            sigmaY: 48 * _softHeight / page.size.height,
            tileMode: TileMode.clamp,
          ),
      );
      final picture = recorder.endRecording();
      final soft = picture.toImageSync(_softWidth.round(), _softHeight.round());
      picture.dispose();
      small.dispose();
      return soft;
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
    if (entering) await _tryOut();
    await _open(calm: calm, entering: entering);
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
      if (_trying) TvTrialScene(picture: _melted),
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
                        child: RawImage(
                          image: image,
                          fit: BoxFit.fill,
                          filterQuality: FilterQuality.medium,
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
