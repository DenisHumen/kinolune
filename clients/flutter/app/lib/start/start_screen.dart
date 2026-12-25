// SPDX-License-Identifier: MPL-2.0
//
// The start screen (DSN-058): the glass mark on the app's background while
// the first screen is not ready yet. The app should start at once, so this
// screen never makes anyone wait:
//
//  * it appears only when the first screen needs longer than [patience];
//  * it goes the moment the app is ready: the app is built below it, takes
//    input at once, and the mark melts away over it. Ready is Home with its
//    content (UI-076): the mark never uncovers a page that is still loading;
//  * a quick start never sees it and pays nothing: not even its pictures
//    are loaded.
//
// A line of light runs once along the edge of the glass, then the mark rests,
// however long the start takes; under Reduce Motion it stands still. The
// native first picture of Android and iOS shows the same mark in the same
// place (launch_background.xml, LaunchScreen.storyboard), so nothing jumps.
// On Windows and Linux the window opens with the first frame, which is this
// screen or the app.
//
// In TV mode of Kinolune OS the app goes on with the start of the computer
// (DIST-043): the same moon in the same place on the same black as on the
// boot screen (distro/branding/plymouth/kinolune), from the first frame.
//
// Pictures: assets/brand/start.png and line.png, made by
// design/scripts/brand-build-v3.mjs.

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

/// Shows the mark while the app is starting. Used by `main` only.
abstract final class StartScreen {
  /// A start shorter than this shows no start screen.
  static const patience = Duration(milliseconds: 400);

  /// How long the mark melts into the first screen.
  static const melt = Duration(milliseconds: 260);

  /// Whether the start screen of Kinolune OS was on the screen just before.
  /// kinolune-session of the OS says so.
  static bool afterBoot = Platform.environment['KINOLUNE_OS_SESSION'] == 'tv';

  static Timer? _timer;
  static bool _shown = false;

  /// Whether the start screen is on screen now.
  @visibleForTesting
  static bool get shown => _shown;

  /// Call first in `main`: from here [patience] is counted.
  static void arm({void Function(Widget app) run = runApp}) {
    dismiss();
    _timer = Timer(afterBoot ? Duration.zero : patience, () async {
      final armed = _timer;
      // The first frame already carries the mark: on a desktop it is the
      // frame that opens the window.
      await Future.wait([_load(_mark), _load(_line)]);
      if (_timer == null || !identical(_timer, armed)) return;
      _timer = null;
      _shown = true;
      run(const StartMark());
    });
  }

  /// Another screen takes over (the library could not be opened): the start
  /// screen will not appear over it.
  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    _shown = false;
  }

  /// What `main` runs at the end: [app] itself after a quick start, [app]
  /// with the mark melting away over it when the start screen was shown. The
  /// mark stays whole until [ready] (null: the first frame of [app]).
  static Widget over(Widget app, {Future<void>? ready}) {
    final wasShown = _shown;
    dismiss();
    return wasShown ? _Melt(ready: ready, child: app) : app;
  }

  // The moon of the boot screen is larger than the 1x picture on any screen.
  static ImageProvider get _mark => afterBoot
      ? const ExactAssetImage('assets/brand/3.0x/start.png')
      : const AssetImage('assets/brand/start.png');
  static ImageProvider get _line => afterBoot
      ? const ExactAssetImage('assets/brand/3.0x/line.png')
      : const AssetImage('assets/brand/line.png');

  static Future<void> _load(ImageProvider image) {
    final done = Completer<void>();
    final ratio =
        PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1;
    final stream = image.resolve(ImageConfiguration(devicePixelRatio: ratio));
    late final ImageStreamListener listener;
    void finish() {
      if (!done.isCompleted) done.complete();
      stream.removeListener(listener);
    }

    // A picture that does not load must not stop the start.
    listener = ImageStreamListener((info, _) {
      info.dispose();
      finish();
    }, onError: (_, _) => finish());
    stream.addListener(listener);
    return done.future;
  }
}

/// The mark in the middle of the window and the light along its edge.
class StartMark extends StatefulWidget {
  const StartMark({super.key, this.still = false});

  /// No light: the mark is already leaving.
  final bool still;

  /// The background of every native first picture (KColors.bg, «Оникс»).
  static final background = PaColorScheme.onyx.bgBase;

  /// The picture; the mark in it is 128 wide, the rest is room for its glow.
  static const side = 160.0;

  /// The same after the boot screen of Kinolune OS, whose moon is 200 pixels
  /// of the screen wide, twice that from 1800 lines on.
  static double sideAfterBoot(Size window, double ratio) =>
      (window.shortestSide * ratio >= 1800 ? 2 : 1) * 247.5 / ratio;

  /// One run of the light.
  static const run = Duration(milliseconds: 1500);

  @override
  State<StartMark> createState() => _StartMarkState();
}

class _StartMarkState extends State<StartMark>
    with SingleTickerProviderStateMixin {
  late final _light = AnimationController(vsync: this, duration: StartMark.run);

  @override
  void initState() {
    super.initState();
    // The settings of the app are not read yet; the system's flag is known.
    final a = PlatformDispatcher.instance.accessibilityFeatures;
    if (widget.still || a.disableAnimations || a.reduceMotion) return;
    _light.forward();
  }

  @override
  void dispose() {
    _light.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ColoredBox(
      color: StartScreen.afterBoot
          ? const Color(
              0xFF000000,
            ) // color-ignore: the black of the boot screen
          : StartMark.background,
      child: StartScreen.afterBoot
          ? LayoutBuilder(
              builder: (context, box) {
                final window = box.biggest;
                final side = StartMark.sideAfterBoot(
                  window,
                  View.of(context).devicePixelRatio,
                );
                return Stack(
                  textDirection: TextDirection.ltr,
                  children: [
                    Positioned(
                      left: (window.width - side) / 2,
                      top: window.height * 500 / 1080 - side / 2,
                      width: side,
                      height: side,
                      child: _picture(),
                    ),
                  ],
                );
              },
            )
          : Center(
              child: SizedBox.square(
                dimension: StartMark.side,
                child: _picture(),
              ),
            ),
    ),
  );

  Widget _picture() => Stack(
    alignment: Alignment.center,
    textDirection: TextDirection.ltr,
    fit: StackFit.expand,
    children: [
      Image(
        image: StartScreen._mark,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      ),
      AnimatedBuilder(
        animation: _light,
        builder: (context, line) => _light.isAnimating
            ? ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (box) => _beam(_light.value, box),
                child: line,
              )
            : const SizedBox.shrink(),
        child: Image(
          image: StartScreen._line,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
        ),
      ),
    ],
  );

  /// The part of the edge that is lit at [t]: a soft wedge that starts at the
  /// upper horn, goes over the back of the moon and fades at both ends. The
  /// same way as `beam` in brand-build-v3.mjs (the boot of Kinolune OS).
  static Shader _beam(double t, Rect box) {
    final eased = Curves.easeInOutSine.transform(t);
    final head = (-70 - 380 * eased) * math.pi / 180;
    final level = math.min(1, math.min(t / .12, (1 - t) / .2)).toDouble();
    Color a(double v) =>
        Color.fromRGBO(255, 255, 255, v * level); // color-ignore: a light mask
    return SweepGradient(
      transform: GradientRotation(head),
      colors: [a(0), a(1), a(.45), a(0), a(0)],
      stops: const [0, 12 / 360, 45 / 360, 90 / 360, 1],
    ).createShader(box);
  }
}

/// [child] with the mark leaving over it once [ready]. From then on the child
/// takes input; only the picture above it fades. Before that nobody can press
/// what they do not see.
class _Melt extends StatefulWidget {
  const _Melt({required this.child, this.ready});

  final Widget child;
  final Future<void>? ready;

  @override
  State<_Melt> createState() => _MeltState();
}

class _MeltState extends State<_Melt> with SingleTickerProviderStateMixin {
  late final _out = AnimationController(vsync: this, duration: StartScreen.melt)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) setState(() => _gone = true);
    });
  late bool _leaving = widget.ready == null;
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    // The first frame of the app is the heavy one; the melt starts after it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.ready case final ready?) {
        unawaited(ready.whenComplete(_leave));
      } else {
        _leave();
      }
    });
  }

  void _leave() {
    if (!mounted) return;
    if (!_leaving) setState(() => _leaving = true);
    _out.forward();
  }

  @override
  void dispose() {
    _out.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    textDirection: TextDirection.ltr,
    fit: StackFit.expand,
    children: [
      // First in the list: it keeps its state when the picture above it goes.
      widget.child,
      if (!_gone)
        IgnorePointer(
          ignoring: _leaving,
          child: FadeTransition(
            opacity: ReverseAnimation(
              CurvedAnimation(parent: _out, curve: Curves.easeOut),
            ),
            child: const StartMark(still: true),
          ),
        ),
    ],
  );
}
