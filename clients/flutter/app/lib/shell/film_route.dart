// SPDX-License-Identifier: MPL-2.0
//
// A film opens out of its poster (DSN-053). The poster that was touched
// grows into the page: its corners straighten, its picture gives way to the
// picture of the page, then the words come ([FilmWords]); the list sinks
// into the dark underneath. Going back the page folds into the same poster.
// One spring drives all of it, so «Back» in the middle turns it round where
// it is, and on a touch screen a swipe from the edge moves it by hand. With
// Reduce Motion, or when the poster is not known (a search result, a link),
// the page opens as any other.
//
// A page that shows the same picture (an album, what is playing, DSN-054)
// marks its place with [FilmLanding]: the picture flies there instead of
// melting into the page, and the page opens round it out of the box it lay
// in. With `pull` the page also follows a finger down, back into that box.

import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlassStill, PaMotion;

import '../theme/kinolune_theme.dart';
import '../theme/page_change.dart' show KPageWords;
import '../tv_mode/parts/tv_floor.dart' show TvFloor;
import '../tv_mode/parts/tv_light.dart' show TvSoftMap;

/// The poster a page grows out of.
@immutable
class FilmOrigin {
  const FilmOrigin({
    required this.id,
    required this.rect,
    required this.radius,
    required this.art,
    this.box,
    this.boxRadius,
  });

  /// What the picture lies in, when the page grows out of all of it (the
  /// mini player); null: the picture itself.
  final Rect? box;
  final double? boxRadius;

  /// The title on the poster.
  final String id;

  /// Global place of the poster.
  final Rect rect;
  final double radius;

  /// The same picture, drawn over the page while it grows.
  final WidgetBuilder art;

  static FilmOrigin? _last;

  /// Remembers the poster under [context] as it is activated; the page that
  /// opens for [id] in the same moment grows out of it.
  static void mark(
    BuildContext? context,
    String id, {
    required double radius,
    required WidgetBuilder art,
    BuildContext? within,
    double? withinRadius,
  }) {
    _last = null;
    final rect = _placeOf(context);
    if (rect == null) return;
    final mark = FilmOrigin(
      id: id,
      rect: rect,
      radius: radius,
      art: art,
      box: _placeOf(within),
      boxRadius: withinRadius,
    );
    _last = mark;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_last, mark)) _last = null;
    });
  }

  static Rect? _placeOf(BuildContext? context) {
    final box = context?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    return rect.isEmpty ? null : rect;
  }

  /// The poster just activated for [id], once.
  static FilmOrigin? take(String id) {
    final last = _last;
    _last = null;
    return last?.id == id ? last : null;
  }
}

/// The page of a film that grows out of [origin].
class FilmRoute<T> extends PageRoute<T> {
  FilmRoute({
    required this.builder,
    required this.origin,
    this.pull = false,
    this.soft,
  });

  final WidgetBuilder builder;
  final FilmOrigin origin;

  /// A finger pulls the page down, back to where it came from.
  final bool pull;

  /// On a TV: the soft light of the poster. Two sharp pictures never show
  /// through each other there (DSN-062): the poster melts into it, and out of
  /// it comes the picture of the page.
  final TvSoftMap? soft;

  /// Where the picture lands in the page; null: it melts into it.
  _FilmLandingState? _landing;

  /// The picture is on its way: its place in the page is empty.
  bool _flying = false;

  Rect? _from;

  /// [FilmOrigin.box] in the same points as [_from].
  Rect? _box;
  Size? _size;

  /// Settles in about half a second, without a bounce at the edges of the
  /// screen.
  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 250,
    ratio: 1,
  );

  /// The poster is all light by here.
  static const melted = .2;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 520);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 420);

  @override
  Simulation? createSimulation({required bool forward}) => SpringSimulation(
    _spring,
    controller!.value,
    forward ? 1 : 0,
    controller!.velocity,
    snapToEnd: true,
    tolerance: const Tolerance(distance: .002, velocity: .02),
  );

  /// Where the poster is inside the navigator; null after the window
  /// changed its size (the poster is somewhere else then).
  Rect? _place(BoxConstraints box) {
    if (_from == null) {
      final nav = navigator?.context.findRenderObject();
      if (nav is! RenderBox || !nav.hasSize) return null;
      // In the points of the navigator: «TV mode» of a computer draws them
      // larger than those of the screen.
      Rect inside(Rect r) => Rect.fromPoints(
        nav.globalToLocal(r.topLeft),
        nav.globalToLocal(r.bottomRight),
      );
      _from = inside(origin.rect);
      _box = switch (origin.box) {
        final box? => inside(box),
        null => null,
      };
      _size = box.biggest;
    }
    return _size == box.biggest ? _from : null;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    child: builder(context),
  );

  /// How far the words beside or under the landing picture travel with it
  /// (DSN-054): on its way it never covers them.
  Offset _carry(double v) {
    final from = _from, landing = _landing;
    if (!_flying || from == null || landing == null || v >= 1) {
      return Offset.zero;
    }
    final to = landing._place(navigator?.context);
    if (to == null) return Offset.zero;
    final at = Rect.lerp(from, to, v)!;
    final centred = (to.center.dx - (_size?.width ?? 0) / 2).abs() < 2;
    return Offset(
      centred
          ? at.center.dx - to.center.dx
          : to.center.dx < (_size?.width ?? 0) / 2
          ? at.right - to.right
          : at.left - to.left,
      at.bottom - to.bottom,
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final page = KPageTransitionsBuilder.withBackdrop(this, child);
    return LayoutBuilder(
      builder: (context, box) {
        final from = _place(box);
        return _EdgeSwipe(
          route: this,
          enabled: KDensity.of(context).isPhone,
          // Any screen under a finger: a tablet, a computer with touch.
          pull: pull && !KDensity.of(context).isTv,
          child: AnimatedBuilder(
            animation: animation,
            child: page,
            builder: (context, child) =>
                _grow(context, box.biggest, from, animation.value, child!),
          ),
        );
      },
    );
  }

  Widget _grow(
    BuildContext context,
    Size size,
    Rect? from,
    double v,
    Widget page,
  ) {
    final whole = Offset.zero & size;
    final landing = from == null ? null : _landing;
    final lands = landing != null;
    final start = lands ? (_box ?? from) : from;
    _flying = lands && v < 1;
    var rect = start == null ? whole : Rect.lerp(start, whole, v)!;
    final tv = KDensity.of(context).isTv;
    if (from != null && !lands && v < 1) {
      // Taller than the page is at this width there would be a dark band
      // under it: by the time the poster is gone the shape is the page's. On
      // a TV the window covers its card and the rim round it first, the page
      // covers the window, and the shape is right when the words come.
      final fit = Curves.easeOut.transform(
        ((tv ? v - melted : v) / (tv ? .3 : .4)).clamp(0.0, 1.0),
      );
      final h = rect.width * size.height / size.width;
      rect = Rect.fromLTWH(
        rect.left,
        rect.top,
        rect.width,
        rect.height + (h - rect.height) * fit,
      );
    }
    final done = v >= 1;
    // The page keeps its layout and is only drawn smaller, as wide as the
    // window: nothing of it is cut off on the way.
    // Round a picture that lands it stands still and the box opens over it.
    final scale = done || lands
        ? 1.0
        : tv
        ? math.max(rect.width / size.width, rect.height / size.height)
        : rect.width / size.width;
    final shift = lands && !done
        ? Offset(size.width / 2 - rect.center.dx, -rect.top)
        : Offset.zero;
    final corner = lands ? (origin.boxRadius ?? origin.radius) : origin.radius;
    final radius = done ? 0.0 : corner * (1 - v) + 84 * v * (1 - v);
    double gone(double from, double to) =>
        1 - Curves.easeInOut.transform(((v - from) / (to - from)).clamp(0, 1));
    final melts = !lands && from != null ? soft : null;
    final poster = from == null || lands
        ? 0.0
        : melts != null
        ? gone(0, melted)
        : gone(0, .42);
    final light = melts == null ? 0.0 : gone(melted, .46);
    // The same tree from the first frame to the last: the page keeps its
    // state.
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: ColoredBox(
            color: KColors.sunken.withValues(
              alpha: done ? 0 : .78 * v.clamp(0.0, 1.0),
            ),
          ),
        ),
        Positioned.fromRect(
          rect: rect,
          child: Opacity(
            key: const ValueKey('film-window'),
            opacity: from == null ? v.clamp(0.0, 1.0) : 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Under the page while the window is taller than it.
                  ColoredBox(color: KColors.bgBase),
                  OverflowBox(
                    alignment: Alignment.topCenter,
                    minWidth: size.width,
                    maxWidth: size.width,
                    minHeight: size.height,
                    maxHeight: size.height,
                    child: Transform(
                      transform: Matrix4.translationValues(
                        shift.dx,
                        shift.dy,
                        0,
                      )..scaleByDouble(scale, scale, 1, 1),
                      alignment: Alignment.topCenter,
                      child: page,
                    ),
                  ),
                  if (light > 0)
                    IgnorePointer(
                      child: RawImage(
                        key: const ValueKey('film-light'),
                        image: melts!.image,
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.medium,
                        opacity: AlwaysStoppedAnimation(light),
                      ),
                    ),
                  if (poster > 0)
                    IgnorePointer(
                      child: ExcludeSemantics(
                        child: Opacity(
                          key: const ValueKey('film-poster'),
                          opacity: poster,
                          child: FittedBox(
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -.4),
                            clipBehavior: Clip.hardEdge,
                            child: SizedBox.fromSize(
                              size: from!.size,
                              child: Builder(builder: origin.art),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (_flying) _flight(from!, landing!, v),
      ],
    );
  }

  /// The picture between the two places. Drawn in one size and only scaled,
  /// so it is decoded once; the small one, known already, lies under it.
  Widget _flight(Rect from, _FilmLandingState landing, double v) {
    final to = landing._place(navigator?.context) ?? from;
    final rect = Rect.lerp(from, to, v)!;
    final t = v.clamp(0.0, 1.0);
    Widget at(Size size) => FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox.fromSize(
        size: size,
        child: Builder(builder: origin.art),
      ),
    );
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(
              origin.radius + (landing.widget.radius - origin.radius) * t,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [at(from.size), if (to != from) at(to.size)],
            ),
          ),
        ),
      ),
    );
  }
}

/// The place in a page where the picture that opened it lands (DSN-054).
/// Outside a [FilmRoute], and once it has landed, it is only [child].
class FilmLanding extends StatefulWidget {
  const FilmLanding({super.key, required this.radius, required this.child});

  final double radius;
  final Widget child;

  @override
  State<FilmLanding> createState() => _FilmLandingState();
}

class _FilmLandingState extends State<FilmLanding> {
  FilmRoute<Object?>? _route;

  /// In the box of [navigator], as laid out last.
  Rect? _place(BuildContext? navigator) {
    final box = context.findRenderObject();
    final nav = navigator?.findRenderObject();
    if (!mounted || box is! RenderBox || nav is! RenderBox) return null;
    if (!box.attached || !box.hasSize || box.size.isEmpty) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(nav),
      Offset.zero & box.size,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = switch (ModalRoute.of(context)) {
      final FilmRoute<Object?> r => r,
      _ => null,
    };
    if (route == _route) return;
    if (_route?._landing == this) _route?._landing = null;
    _route = route?.._landing = this;
  }

  @override
  void dispose() {
    if (_route?._landing == this) _route?._landing = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final route = _route;
    if (route == null) return widget.child;
    return AnimatedBuilder(
      animation: route.animation!,
      child: widget.child,
      builder: (context, child) => Visibility.maintain(
        visible: !(route._flying && route.animation!.value < 1),
        child: child!,
      ),
    );
  }
}

/// A swipe from the start edge, and with [pull] one down anywhere the page
/// does not scroll, folds the page back into its poster under the finger;
/// let go early and it opens again.
class _EdgeSwipe extends StatefulWidget {
  const _EdgeSwipe({
    required this.route,
    required this.enabled,
    required this.pull,
    required this.child,
  });

  final FilmRoute<Object?> route;

  /// From the edge.
  final bool enabled;

  /// Down, only a finger.
  final bool pull;
  final Widget child;

  @override
  State<_EdgeSwipe> createState() => _EdgeSwipeState();
}

class _EdgeSwipeState extends State<_EdgeSwipe> {
  static const _edge = 24.0;
  NavigatorState? _nav;

  // The route's own controller is what the finger moves.
  // ignore: invalid_use_of_protected_member
  AnimationController? get _c => widget.route.controller;

  double get _sign => Directionality.of(context) == TextDirection.rtl ? -1 : 1;

  void _start(DragStartDetails _) {
    if (!widget.route.isCurrent || widget.route.isFirst) return;
    _nav = widget.route.navigator?..didStartUserGesture();
  }

  void _move(DragUpdateDetails d) {
    // Closed meanwhile (the system's Back): the page is on its way out.
    if (_nav == null || !widget.route.isCurrent) return;
    _c?.value -= d.primaryDelta! * _sign / (context.size!.width * .9);
  }

  void _pull(DragUpdateDetails d) {
    if (_nav == null || !widget.route.isCurrent) return;
    _c?.value -= d.primaryDelta! / (context.size!.height * .8);
  }

  void _end(double velocity) {
    final nav = _nav, c = _c;
    _nav = null;
    if (nav == null) return;
    if (c == null || !widget.route.isCurrent) {
      // Nothing to decide any more, and the page under it must not close.
    } else if (velocity > 500 || c.value < .62) {
      nav.pop();
    } else {
      c.animateWith(SpringSimulation(FilmRoute._spring, c.value, 1, 0));
    }
    nav.didStopUserGesture();
  }

  @override
  void dispose() {
    // Taken away under the finger: the navigator still waits for its end.
    if (_nav case final nav?) {
      _nav = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (nav.mounted) nav.didStopUserGesture();
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      GestureDetector(
        excludeFromSemantics: true,
        supportedDevices: const {PointerDeviceKind.touch},
        onVerticalDragStart: widget.pull ? _start : null,
        onVerticalDragUpdate: widget.pull ? _pull : null,
        onVerticalDragEnd: widget.pull
            ? (d) => _end(d.primaryVelocity ?? 0)
            : null,
        onVerticalDragCancel: widget.pull ? () => _end(0) : null,
        child: widget.child,
      ),
      if (widget.enabled)
        PositionedDirectional(
          start: 0,
          top: 0,
          bottom: 0,
          width: _edge,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            onHorizontalDragStart: _start,
            onHorizontalDragUpdate: _move,
            onHorizontalDragEnd: (d) => _end((d.primaryVelocity ?? 0) * _sign),
            onHorizontalDragCancel: () => _end(0),
          ),
        ),
    ],
  );
}

/// The words of a page that grows out of its poster: they come after the
/// picture and leave before it, so nothing half transparent lies over the
/// poster. On any other page they are simply there.
class FilmWords extends StatefulWidget {
  const FilmWords({super.key, required this.child}) : _sliver = false;

  /// The same for a sliver: the rows under the picture (DSN-054).
  const FilmWords.sliver({super.key, required Widget sliver})
    : child = sliver,
      _sliver = true;

  final Widget child;
  final bool _sliver;

  @override
  State<FilmWords> createState() => _FilmWordsState();
}

class _FilmWordsState extends State<FilmWords> {
  Animation<double>? _words;

  /// [_words] of a [FilmRoute], made here.
  CurvedAnimation? _own;
  FilmRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_words != null) return;
    if (ModalRoute.of(context) case final FilmRoute<Object?> r) {
      _route = r;
      _words = _own = CurvedAnimation(
        parent: r.animation!,
        // Under words that travel with a landing picture the rows wait
        // until those are nearly in place.
        curve: widget._sliver
            ? const Interval(.8, 1, curve: Curves.easeOut)
            : const Interval(.5, .92, curve: Curves.easeOut),
      );
    } else {
      // A page that came in place of another one on a TV.
      _words = KPageWords.take(context);
    }
    _words?.addListener(_faded);
    _fading = (_words?.value ?? 1) < 1;
  }

  /// While the words fade in, glass among them has no page to bend.
  bool _fading = false;

  void _faded() {
    final fading = _words!.value < 1;
    if (fading != _fading) setState(() => _fading = fading);
  }

  @override
  void dispose() {
    _words?.removeListener(_faded);
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final opacity = _words ?? kAlwaysCompleteAnimation;
    final child = PaGlassStill(still: _fading, child: widget.child);
    return widget._sliver
        ? SliverFadeTransition(
            opacity: opacity,
            alwaysIncludeSemantics: true,
            sliver: child,
          )
        : FadeTransition(
            opacity: opacity,
            alwaysIncludeSemantics: true,
            child: switch (_route) {
              null => child,
              final route => AnimatedBuilder(
                animation: route.animation!,
                child: child,
                builder: (context, child) => Transform.translate(
                  offset: route._carry(route.animation!.value),
                  child: child,
                ),
              ),
            },
          );
  }
}

/// The route of a title's page: out of its poster when it was just
/// activated, the usual one otherwise.
Route<void> filmRoute(
  BuildContext context,
  String id,
  WidgetBuilder page, {
  bool pull = false,
}) {
  final origin = FilmOrigin.take(id);
  if (origin == null || PaMotion.of(context).reduceMotion) {
    return MaterialPageRoute<void>(builder: page);
  }
  return FilmRoute<void>(
    builder: page,
    origin: origin,
    pull: pull,
    soft: KDensity.of(context).isTv ? TvFloor.instance.focused : null,
  );
}
