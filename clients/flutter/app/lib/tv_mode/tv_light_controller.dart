// SPDX-License-Identifier: MPL-2.0
//
// The one lamp of the TV mode (DSN-061, docs/design/tv-mode.md 3.2). Pages
// never draw the light: they ask for it — a picture, where it stands, how it
// shines — and the layer under all navigators (TvRoot) draws what the page
// on screen asked for.
//
// Who is heard: the top page of the open section. A hidden section, a page
// under another one are not. A menu or a dialog is no page: it leaves the
// light where it is. So in every frame there is exactly one owner, and it
// changes in the very frame the page does.
//
// The question is asked when the layer paints, not when a page is built:
// [TvLightController] tells its listeners to paint again. It may tell them
// while the tree is being built, so only a painter listens to it directly.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../shell/section_active.dart';

/// The picture a light comes from.
@immutable
class TvLightArt {
  const TvLightArt({this.backdropUrl, this.posterUrl, required this.seed});

  final String? backdropUrl;
  final String? posterUrl;

  /// The title, for art that is drawn.
  final String seed;

  /// Nothing to light the room with.
  bool get isEmpty => (backdropUrl ?? '').isEmpty && (posterUrl ?? '').isEmpty;

  @override
  bool operator ==(Object other) =>
      other is TvLightArt &&
      other.backdropUrl == backdropUrl &&
      other.posterUrl == posterUrl &&
      other.seed == seed;

  @override
  int get hashCode => Object.hash(backdropUrl, posterUrl, seed);

  @override
  String toString() => 'TvLightArt($seed)';
}

/// How the picture shines.
enum TvLightKind {
  /// The large picture from edge to edge, over its own light.
  picture,

  /// Light on the floor under what has the focus, and on the walls.
  room,

  /// What is left of the last light on a page without a picture.
  rest,
}

/// What a page asks for.
@immutable
class TvLightAsk {
  const TvLightAsk({
    required this.art,
    required this.kind,
    this.strength = 1,
    this.place = _nowhere,
  }) : assert(strength >= 0 && strength <= 1);

  /// The light of a page that asks for nothing.
  static const neutral = TvLightAsk(art: null, kind: TvLightKind.rest);

  final TvLightArt? art;
  final TvLightKind kind;

  /// 0…1, of what the design allows for [kind].
  final double strength;

  /// Where the picture stands on the canvas, read while the layer paints: a
  /// scroll or the spring of the focus moves the light without a rebuild.
  /// Null: nowhere on screen.
  final Rect? Function() place;

  static Rect? _nowhere() => null;
}

/// The page of a [TvLightController], for the tests and the log.
abstract interface class TvLightOwner {
  TvLightAsk get ask;

  /// The route it is.
  Route<Object?>? get route;
}

class TvLightController extends ChangeNotifier {
  final _pages = <_TvLightPageState>[];
  bool _disposed = false;

  /// Every page that is heard now. Exactly one while the app shows a page;
  /// a list only so that a test can see when it is not.
  @visibleForTesting
  List<TvLightOwner> get heard {
    final heard = [
      for (final p in _pages)
        if (_isHeard(p)) p,
    ];
    // A page that holds a navigator speaks through the page inside it.
    return [
      for (final p in heard)
        if (!heard.any((q) => q._parent == p)) p,
    ];
  }

  /// Whose light burns now; null before the first page.
  TvLightOwner? get owner {
    final h = heard;
    return h.isEmpty ? null : h.last;
  }

  /// What the layer draws.
  TvLightAsk get ask => owner?.ask ?? TvLightAsk.neutral;

  bool _isHeard(_TvLightPageState p) =>
      p._active &&
      _isTop(p) &&
      switch (p._parent) {
        final parent? => _isHeard(parent),
        null => true,
      };

  /// No page over it in its navigator. One that is being closed is not over
  /// anything any more: the light goes back with the first frame of that.
  bool _isTop(_TvLightPageState p) {
    final route = p.route;
    if (route == null) return true;
    if (!route.isActive) return false;
    final over = _pages.lastWhere(
      (q) => q._navigator == p._navigator && (q.route?.isActive ?? false),
      orElse: () => p,
    );
    return over == p;
  }

  void _add(_TvLightPageState p) {
    _pages.add(p);
    _changed();
  }

  void _remove(_TvLightPageState p) {
    _pages.remove(p);
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // ---- the picture that flies from a card into a page and back

  AnimationController? _clock;

  /// The layer lends its clock while it is there.
  set clock(AnimationController? clock) {
    _clock?.removeListener(_changed);
    _clock?.removeStatusListener(_onClock);
    _land();
    _clock = clock
      ?..addListener(_changed)
      ..addStatusListener(_onClock);
  }

  TvLightFlight? _flight;

  /// The picture the layer holds for a card now; null: none.
  TvLightFlight? get flight => _flight;

  /// How far it is: 0 on the card, 1 the whole screen.
  double get flown => _flight == null ? 0 : _clock?.value ?? 1;

  /// A card gives its picture to the layer, which grows it from [from] to
  /// the whole screen over [duration]. From this frame on the card does not
  /// draw it ([TvLightFlight.lent]). One that is still away lands at once.
  TvLightFlight give(
    TvLightArt art, {
    required Rect? Function() from,
    required Duration duration,
  }) {
    _land();
    final flight = _flight = TvLightFlight._(art, from);
    final clock = _clock;
    if (clock == null || duration == Duration.zero) {
      clock?.value = 1;
    } else {
      clock
        ..value = 0
        ..animateTo(1, duration: duration);
    }
    _changed();
    return flight;
  }

  /// «Back»: the layer takes the picture of [flight] to its card again, from
  /// wherever it is now; pressed half way, the way back is as much shorter.
  /// In the last frame the card has it back.
  void takeBack(TvLightFlight flight, {required Duration duration}) {
    if (flight != _flight) return;
    final clock = _clock;
    if (clock == null || clock.value == 0 || duration == Duration.zero) {
      return _land();
    }
    clock.animateBack(0, duration: duration * clock.value);
  }

  void _onClock(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) _land();
  }

  void _land() {
    final flight = _flight;
    if (flight == null) return;
    _flight = null;
    // The clock may still run towards a page that is gone.
    if (_clock case final clock? when clock.isAnimating) clock.stop();
    flight._lent.value = false;
    _changed();
  }

  @override
  void dispose() {
    clock = null;
    _disposed = true;
    super.dispose();
  }

  /// The light of the TV mode around [context]; null outside of it.
  static TvLightController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TvLightScope>()?.light;
}

/// A picture on its way between a card and a page.
class TvLightFlight {
  TvLightFlight._(this.art, this.from);

  final TvLightArt art;

  /// The place of the card, read while the layer paints.
  final Rect? Function() from;

  final _lent = ValueNotifier(true);

  /// The layer draws the picture, the card does not.
  ValueListenable<bool> get lent => _lent;
}

/// Hands [light] down to the pages; null: this is no TV.
class TvLightScope extends InheritedWidget {
  const TvLightScope({super.key, required this.light, required super.child});

  final TvLightController? light;

  @override
  bool updateShouldNotify(TvLightScope old) => old.light != light;
}

/// Every page of the app stands in one of these (KPageTransitionsBuilder):
/// it is who the light may belong to. Outside the TV mode it is only
/// [child].
class TvLightPage extends StatefulWidget {
  const TvLightPage({super.key, required this.route, required this.child});

  final ModalRoute<Object?> route;
  final Widget child;

  @override
  State<TvLightPage> createState() => _TvLightPageState();
}

class _TvLightPageState extends State<TvLightPage> implements TvLightOwner {
  TvLightController? _light;
  _TvLightPageState? _parent;
  bool _active = false;

  /// What the parts of the page ask for, the last one is the page's.
  final _sources = <_TvLightSourceState>[];

  @override
  Route<Object?>? get route => widget.route;

  /// Kept: a route that is closed has none.
  NavigatorState? _navigator;

  @override
  TvLightAsk get ask => _sources.lastOrNull?.widget.ask ?? TvLightAsk.neutral;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _parent = context.findAncestorStateOfType<_TvLightPageState>();
    _navigator = widget.route.navigator ?? _navigator;
    _active = SectionActive.of(context);
    final light = TvLightController.maybeOf(context);
    // Told of a page that came over this one or left.
    ModalRoute.isCurrentOf(context);
    if (light != _light) {
      _light?._remove(this);
      _light = light?.._add(this);
    } else {
      light?._changed();
    }
  }

  void _add(_TvLightSourceState s) {
    _sources.add(s);
    _light?._changed();
  }

  void _remove(_TvLightSourceState s) {
    _sources.remove(s);
    _light?._changed();
  }

  @override
  void dispose() {
    _light?._remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Asks for the light of its page with [ask] while it is in the tree. The
/// place of the picture is the box of [child] unless [ask] says another.
class TvLightSource extends StatefulWidget {
  const TvLightSource({super.key, required this.ask, required this.child});

  final TvLightAsk ask;
  final Widget child;

  @override
  State<TvLightSource> createState() => _TvLightSourceState();
}

class _TvLightSourceState extends State<TvLightSource> {
  _TvLightPageState? _page;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final page = context.findAncestorStateOfType<_TvLightPageState>();
    if (page == _page) return;
    _page?._remove(this);
    _page = page?.._add(this);
  }

  @override
  void didUpdateWidget(TvLightSource old) {
    super.didUpdateWidget(old);
    _page?._light?._changed();
  }

  @override
  void dispose() {
    _page?._remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Draws the light. The large picture, the floor and the walls come with
/// DSN-062; until then the room is the even colour of the page, and the pages
/// still draw their own light over it.
class TvLightPainter extends CustomPainter {
  TvLightPainter({required this.light, required this.base})
    : super(repaint: light);

  final TvLightController light;
  final Color base;

  /// Told what every painted frame shows, for the tests.
  @visibleForTesting
  static void Function(TvLightController light)? onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint?.call(light);
    canvas.drawRect(Offset.zero & size, Paint()..color = base);
  }

  @override
  bool shouldRepaint(TvLightPainter old) =>
      old.light != light || old.base != base;
}
