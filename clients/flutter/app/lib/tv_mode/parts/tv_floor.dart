// SPDX-License-Identifier: MPL-2.0
//
// The light on the floor (DSN-062, docs/design/tv-mode.md 3.1): on a TV the
// card in the focus shines on what is under it, in its own colours. It lies
// under every card of the page, so the background of the page draws it
// (KRoomBackdrop) and not the card: a neighbour painted later would cover a
// half of it. The same light lies over the whole window, quieter: the walls.
// Where a large picture lights the room there are none.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlowBrush, PaMotion;

import '../../theme/kinolune_theme.dart' show KDensity;
import '../../theme/room.dart' show KRoom;
import 'tv_light.dart';

/// The lamps that burn now: of the card in the focus and, for a moment, of
/// the one before it.
class TvFloor extends ChangeNotifier {
  TvFloor._();

  static final instance = TvFloor._();

  final _lamps = <TvFloorLampState>[];

  /// How strong at most, and how light the floor under a caption gets.
  static const strength = .38;

  /// The luminance of `#4A4A4C`: the quiet words keep 4.5:1 on it.
  static const _lightest = .069;

  /// The share of [map] that lies on the floor.
  static double strengthOf(TvSoftMap map) => map.peak <= 0
      ? strength
      // The share is one of the colours of the screen, luminance is linear.
      : math.min(strength, math.pow(_lightest / map.peak, 1 / 2.2).toDouble());

  void _changed() => notifyListeners();

  /// The soft light of the card in the focus: what its picture melts into on
  /// the way to its page. Null without one, or while it is being made.
  TvSoftMap? get focused =>
      _lamps.where((l) => l.mounted && l._on).lastOrNull?._map;

  /// How strong the walls are: the same light over the whole window, under
  /// everything (3.1). A page with a large picture has none.
  static const walls = .14;

  /// What the floor adds to [on] of the walls: under a caption both together
  /// are no lighter than [strengthOf] allows.
  static double floorOver(TvSoftMap map, double on) =>
      math.max(0, (strengthOf(map) - on) / (1 - on));

  /// How much of the walls of [room] is lit now, 0…1: what else shines in it
  /// goes down by as much.
  double lit(KRoom room) {
    var most = 0.0;
    for (final lamp in _lamps) {
      if (lamp._room == room && lamp._map != null) {
        most = math.max(most, lamp.light);
      }
    }
    return most;
  }

  /// Draws the light of the lamps of [room] in [page], the box painted now,
  /// which stands at [offset] in a window of [window]: every page and the
  /// menu show their part of the same walls. [bare]: how far the room is
  /// without a large picture.
  void paint(
    Canvas canvas,
    RenderBox page, {
    required KRoom room,
    required Size window,
    required Offset offset,
    required double bare,
    required PaGlowBrush brush,
  }) {
    for (final lamp in _lamps) {
      final map = lamp._map;
      if (lamp._room != room || map == null || lamp.light <= 0) continue;
      // Of another page: only its walls are seen here.
      final box = lamp._boxIn(page);
      final on = math.min(walls, strengthOf(map)) * bare;
      brush.paint(
        canvas,
        Offset.zero & page.size,
        map: map.image,
        window: -offset & window,
        walls: on * lamp.light,
        floor: box == null
            ? Offset.zero & page.size
            : Rect.fromCenter(
                center: box.bottomCenter,
                width: box.width * 2.2,
                height: box.height * 1.6,
              ),
        strength: box == null ? 0 : floorOver(map, on) * lamp.light,
      );
    }
  }
}

/// [child], the picture of a card at [url], shines on the floor of its page
/// while [focused] on a TV.
class TvFloorLamp extends StatefulWidget {
  const TvFloorLamp({
    super.key,
    required this.focused,
    required this.url,
    required this.seed,
    required this.child,
  });

  final bool focused;
  final String? url;
  final String seed;
  final Widget child;

  @override
  State<TvFloorLamp> createState() => TvFloorLampState();
}

class TvFloorLampState extends State<TvFloorLamp>
    with SingleTickerProviderStateMixin {
  AnimationController? _fade;
  TvSoftMap? _map;
  final _scrolls = <ScrollPosition>[];
  bool _on = false;
  KRoom? _room;

  /// How much of it there is, 0…1.
  double get light => _fade?.value ?? 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _room = KRoom.maybeOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(TvFloorLamp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_on && (oldWidget.url != widget.url || oldWidget.seed != widget.seed)) {
      unawaited(_load());
    }
    _sync();
  }

  void _sync() {
    final on = widget.focused && KDensity.of(context).isTv;
    if (on == _on) return;
    _on = on;
    final motion = PaMotion.of(context);
    final fade = _fade ??= AnimationController(vsync: this)
      ..addListener(TvFloor.instance._changed)
      ..addStatusListener((s) {
        if (s == AnimationStatus.dismissed && !_on) _leave();
      });
    fade.duration = motion.duration(TvLargePicture.pass);
    if (on) {
      _follow();
      if (!TvFloor.instance._lamps.contains(this)) {
        TvFloor.instance._lamps.add(this);
      }
      unawaited(_load());
      fade.forward();
    } else {
      fade.reverse();
    }
  }

  Future<void> _load() async {
    final url = widget.url, seed = widget.seed;
    _map = TvSoftMap.peek(url, seed);
    if (_map != null) return;
    final map = await TvSoftMap.of(url, seed);
    if (!mounted || widget.url != url || widget.seed != seed) return;
    _map = map;
    if (_on) TvFloor.instance._changed();
  }

  /// The page is drawn apart from what scrolls over it.
  void _follow() {
    _unfollow();
    for (
      var s = Scrollable.maybeOf(context);
      s != null;
      s = Scrollable.maybeOf(s.context)
    ) {
      _scrolls.add(s.position..addListener(TvFloor.instance._changed));
    }
  }

  void _unfollow() {
    for (final s in _scrolls) {
      s.removeListener(TvFloor.instance._changed);
    }
    _scrolls.clear();
  }

  void _leave() {
    _unfollow();
    TvFloor.instance._lamps.remove(this);
  }

  Rect? _boxIn(RenderBox page) {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    for (RenderObject? at = box; at != page; at = at.parent) {
      if (at == null) return null;
    }
    return MatrixUtils.transformRect(
      box.getTransformTo(page),
      Offset.zero & box.size,
    );
  }

  @override
  void dispose() {
    _leave();
    _fade?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
