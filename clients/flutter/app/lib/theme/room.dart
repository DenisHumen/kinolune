// SPDX-License-Identifier: MPL-2.0
//
// «The screen lights the room» (DSN-053). The window is one dark
// room; the art at the top of a page is its screen and the only lamp. Every
// page draws its part of the same light (KBackdrop), so it runs on unbroken
// under the sidebar, the menu and a page that is just opening; another film
// is another light, cross-faded.
//
// A page with art puts a [KRoomSource] around it. A page without one
// (Settings, Search) keeps the light of the last film, quiet, from above the
// window: the film is still on somewhere, the interface has no colour of its
// own.
//
// Cost: a field of light is worked out once per picture (PaRoomField), a
// frame draws one quad and only while the light changes or the art scrolls.
// On a weak device the light stands still while the page scrolls.

import 'dart:math' as math;
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../shell/section_active.dart';
import '../tv_mode/parts/tv_floor.dart' show TvFloor;
import '../widgets/k_panel.dart' show KPanel;
import 'kinolune_theme.dart';

/// The brightest light the pages of the palette take: the small grey text
/// keeps 4.5:1 on the page and on a panel ([PaRoomField.ceilingFor]).
double get roomCeiling {
  final (base, text) = (KColors.bgBase, KColors.textSecondary);
  final known = _ceiling;
  if (known != null && known.$1 == base && known.$2 == text) return known.$3;
  final ceiling = PaRoomField.ceilingFor(base, [
    (text, base.withValues(alpha: 0)),
    (text, KPanel.matte),
    (KColors.textTertiary, base.withValues(alpha: 0)),
  ]);
  _ceiling = (base, text, ceiling);
  return ceiling;
}

(Color, Color, double)? _ceiling;

/// The lightest the page gets under a lamp: what colours chosen by other
/// people (the names of a chat) are corrected against.
Color get roomLightest {
  final add = math.pow(roomCeiling, 1 / 2.2).toDouble();
  double on(double base) => math.min(1, base + add * (1 - base) + 1 / 255);
  final base = KColors.bgBase;
  return Color.from(
    alpha: 1,
    red: on(base.r),
    green: on(base.g),
    blue: on(base.b),
  );
}

/// Where the light comes from now, and how far it has changed.
class KRoom extends ChangeNotifier {
  final _sources = <_KRoomSourceState>[];

  /// The box of the whole window; the coordinates of every lamp.
  RenderBox? Function() _window = () => null;

  /// Starts the cross-fade to a new lamp (the root backdrop owns the clock).
  void Function() _start = () {};

  PaRoomLamp? _from, _to;
  Object? _key;

  /// The art [_key] stands for could not be read: the page is dark, and the
  /// file is not asked for again until another art comes.
  bool _dark = false;
  double _t = 1;
  double _fromGain = 0;

  /// Whether the light that is on, and the one before it, came without art of
  /// the page: a card in the focus may light the room then (a TV).
  bool _bare = true, _wasBare = true;

  /// How far the page is without art of its own, 0…1.
  double get bare => (_bare ? _t : 0) + (_wasBare ? 1 - _t : 0);
  int _ticket = 0;
  bool _disposed = false;

  /// A weak device: the light does not follow the scrolling.
  bool _calm = false;

  /// How strong the light of a page without art of its own is.
  static const quietGain = .44;

  /// The light going out and the one coming up.
  (PaRoomLamp?, PaRoomLamp?) get lamps =>
      (_t >= 1 ? null : _from?.dimmed(_fromGain * (1 - _t)), _to?.dimmed(_t));

  /// The colour the light has now: rims that catch it take this one. Null
  /// without a light.
  Color? get colour => _to?.field.mean;

  set _progress(double t) {
    _t = t;
    if (!_disposed) notifyListeners();
  }

  void _add(_KRoomSourceState s) {
    _sources.add(s);
    _pick();
  }

  void _remove(_KRoomSourceState s) {
    _sources.remove(s);
    _pick();
  }

  _KRoomSourceState? get _active {
    for (final s in _sources.reversed) {
      if (s.mounted && s._shown) return s;
    }
    return null;
  }

  /// Takes the light of the page on screen.
  void _pick() {
    if (_disposed) return;
    final active = _active;
    // Pages that leave in one frame are removed one by one: the next in line
    // may be gone already, and its picture cannot be asked for any more.
    final source = active ?? _sources.where((s) => s.mounted).lastOrNull;
    if (source == null) return;
    final screen = active == null ? _quietScreen() : active._screen();
    if (screen == null) return;
    final quiet = active == null;
    final key = (source._key, quiet);
    if (key == _key) {
      if (!_dark) _move(screen, quiet ? quietGain : _gainOf(screen));
      return;
    }
    final wasDark = _dark;
    _dark = false;
    // Settings after a film page: the light that was on, not Home's. A light
    // still being worked out comes too late: its film is not on screen. A
    // film without a picture left the page dark; what `_to` holds then is the
    // light of the one before it.
    if (quiet && _to != null && !wasDark) {
      _key = key;
      ++_ticket;
      _swap(
        PaRoomLamp(field: _to!.field, screen: screen, gain: quietGain),
        bare: true,
      );
      return;
    }
    _key = key;
    final ticket = ++_ticket;
    final aspect = (screen.width / screen.height).clamp(.5, 4.0);
    void lit(PaRoomField? field) {
      if (_disposed || ticket != _ticket) return;
      if (field == null) {
        _dark = true;
        // Not the light of the film before: its picture is gone.
        if (_to case final to? when to.gain > 0) {
          _swap(
            PaRoomLamp(field: to.field, screen: to.screen, gain: 0),
            bare: true,
          );
        }
        return;
      }
      _swap(
        PaRoomLamp(
          field: field,
          screen: active == null ? screen : (active._screen() ?? screen),
          gain: quiet ? quietGain : _gainOf(screen),
        ),
        bare: quiet,
      );
    }

    final known = source.widget.peek(aspect);
    if (known != null) return lit(known);
    unawaited(source.widget.load(aspect).then(lit));
  }

  void _swap(PaRoomLamp next, {required bool bare}) {
    // As with the lamps: goes on from the one that is stronger now.
    if (_t >= .5) _wasBare = _bare;
    _bare = bare;
    // Interrupted half way: goes on from the light that is stronger now.
    if (_t < .5 && _from != null) {
      _fromGain = _fromGain * (1 - _t);
    } else {
      _from = _to;
      _fromGain = _t;
    }
    _to = next;
    _t = 0;
    _start();
  }

  /// The art scrolls: its light goes with it, but a part of it stays in the
  /// room when the screen has left the window.
  void _move(Rect screen, double gain) {
    final to = _to;
    if (to == null || (to.screen == screen && to.gain == gain)) return;
    if (_calm && (to.screen.width - screen.width).abs() < .5) return;
    _to = PaRoomLamp(field: to.field, screen: screen, gain: gain);
    if (!_disposed) notifyListeners();
  }

  /// The less of the screen is in the window, the quieter its light.
  static double _gainOf(Rect screen) =>
      quietGain +
      (1 - quietGain) * (screen.bottom / screen.height).clamp(0.0, 1.0);

  /// Above the window: only the lower part of the light reaches in.
  Rect? _quietScreen() {
    final box = _window();
    if (box == null || !box.hasSize) return null;
    final s = box.size;
    final h = s.height * .62;
    return Rect.fromLTWH(0, -h * 1.04, s.width, h);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// The room of [context]'s window; null outside a [KRoomHost].
  static KRoom? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_KRoomScope>()?.room;
}

class _KRoomScope extends InheritedWidget {
  const _KRoomScope({required this.room, required super.child});

  final KRoom room;

  @override
  bool updateShouldNotify(_KRoomScope old) => old.room != room;
}

/// The page colour under [child], lit by the room. The first one of a window
/// owns the room; the ones under it draw their part of the same light.
class KRoomBackdrop extends StatefulWidget {
  const KRoomBackdrop({super.key, required this.base, required this.child});

  final Color base;
  final Widget child;

  @override
  State<KRoomBackdrop> createState() => _KRoomBackdropState();
}

class _KRoomBackdropState extends State<KRoomBackdrop>
    with SingleTickerProviderStateMixin {
  KRoom? _own;
  AnimationController? _fade;
  final _brush = PaRoomBrush();
  final _glow = PaGlowBrush();

  KRoom _room(BuildContext context) {
    final above = KRoom.maybeOf(context);
    if (above != null) return above;
    return _own ??= KRoom()
      .._window = _paintBox
      .._start = _startFade;
  }

  /// The painted box: the first one under this widget.
  RenderBox? _paintBox() =>
      mounted ? context.findRenderObject() as RenderBox? : null;

  void _startFade() {
    final motion = PaMotion.of(context);
    final fade = _fade ??= AnimationController(vsync: this)
      ..addListener(() {
        _own!._progress = Curves.easeOutCubic.transform(_fade!.value);
      });
    if (motion.reduceMotion) {
      fade.value = 1;
      _own!._progress = 1;
      return;
    }
    // Light answers at once and settles slower than things move.
    fade
      ..duration =
          _own!._active?.widget.settle ?? motion.crossfadeArt.duration * 1.6
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _fade?.dispose();
    _own?.dispose();
    _brush.dispose();
    _glow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final room = _room(context);
    final calm =
        PaGlassSettings.maybeOf(context)?.performance ==
        PaPerformanceProfile.reduced;
    if (_own case final own?) own._calm = calm;
    final off = PaAmbientLight.modeOf(context) == PaAmbientMode.off;
    final body = CustomPaint(
      painter: _RoomPainter(
        room: room,
        brush: _brush,
        glow: _glow,
        base: widget.base,
        lit: !off,
        box: _paintBox,
        // Where this page stands in the window: its navigator does not move
        // with the page's transition.
        origin: _own != null
            ? null
            : () => _originOf(Navigator.maybeOf(context)?.context, room),
      ),
      child: RepaintBoundary(child: widget.child),
    );
    return _own == null ? body : _KRoomScope(room: room, child: body);
  }

  static Offset _originOf(BuildContext? navigator, KRoom room) {
    final box = navigator?.findRenderObject();
    final window = room._window();
    if (box is! RenderBox || window == null || !box.attached) {
      return Offset.zero;
    }
    if (_holds(box, window)) return Offset.zero;
    return box.localToGlobal(Offset.zero, ancestor: window);
  }
}

/// Whether [window] stands inside [navigator]: a page of its own room, such
/// as the player of a stream. It moves with its transition as a whole, so
/// the navigator says nothing about where things stand in it.
bool _holds(RenderBox navigator, RenderBox window) {
  RenderObject? at = window.parent;
  while (at != null && !identical(at, navigator)) {
    at = at.parent;
  }
  return at != null;
}

class _RoomPainter extends CustomPainter {
  _RoomPainter({
    required this.room,
    required this.brush,
    required this.glow,
    required this.base,
    required this.lit,
    required this.origin,
    required this.box,
  }) : super(repaint: lit ? Listenable.merge([room, TvFloor.instance]) : null);

  /// What this paints on, to find the card of the floor in it.
  final RenderBox? Function() box;

  final KRoom room;
  final PaRoomBrush brush;
  final PaGlowBrush glow;
  final Color base;
  final bool lit;
  final Offset Function()? origin;

  @override
  void paint(Canvas canvas, Size size) {
    final (from, to) = lit ? room.lamps : (null, null);
    final offset = origin?.call() ?? Offset.zero;
    final bare = room.bare;
    // One lamp in the room: the light left by the last film goes out as that
    // of the card in the focus comes up (a TV).
    final left = lit ? 1 - TvFloor.instance.lit(room) * bare : 1.0;
    PaRoomLightPainter(
      base: base,
      from: from?.dimmed(left),
      to: to?.dimmed(left),
      offset: offset,
      brush: brush,
    ).paint(canvas, size);
    // Under all the cards of the page.
    if (box() case final page? when lit) {
      TvFloor.instance.paint(
        canvas,
        page,
        room: room,
        window: room._window()?.size ?? size,
        offset: offset,
        bare: bare,
        brush: glow,
      );
    }
  }

  @override
  bool shouldRepaint(_RoomPainter old) =>
      old.room != room || old.base != base || old.lit != lit;
}

/// Makes [child], the art of a page, the lamp of the room while the page is
/// on screen.
class KRoomSource extends StatefulWidget {
  const KRoomSource({
    super.key,
    required this.art,
    required this.peek,
    required this.load,
    required this.child,
    this.settle,
  });

  /// How long its light takes to come up; null: as everywhere. Music is
  /// listened to, not leafed through: its room changes slowly (DSN-071).
  final Duration? settle;

  /// What is shown: another value is another light.
  final Object art;

  /// The light of [art] on a screen of an aspect, when it is known.
  final PaRoomField? Function(double aspect) peek;

  /// Works it out.
  final Future<PaRoomField?> Function(double aspect) load;

  final Widget child;

  @override
  State<KRoomSource> createState() => _KRoomSourceState();
}

class _KRoomSourceState extends State<KRoomSource> {
  KRoom? _room;
  ScrollPosition? _scroll;
  bool _shown = false;

  /// The art's place in the window and the scroll offset it had there.
  Rect? _rect;
  double _at = 0;

  Object get _key => widget.art;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_onScroll);
      _scroll = scroll?..addListener(_onScroll);
    }
    final shown =
        SectionActive.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        PaAmbientLight.modeOf(context) != PaAmbientMode.off;
    final room = KRoom.maybeOf(context);
    final changed = shown != _shown;
    _shown = shown;
    if (room != _room) {
      // After the frame: the tree is being built, the boxes are not there.
      final before = _room;
      _room = room;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        before?._remove(this);
        if (mounted && _room == room) room?._add(this);
      });
    } else if (changed) {
      _later(() => room?._pick());
    } else {
      _later(_measured);
    }
  }

  @override
  void didUpdateWidget(KRoomSource old) {
    super.didUpdateWidget(old);
    _later(_measured);
  }

  void _measured() {
    _rect = null;
    _room?._pick();
  }

  void _later(VoidCallback run) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) run();
      });

  void _onScroll() {
    if (_shown) _room?._pick();
  }

  /// The art in the window, as it stands without the page's transition.
  Rect? _screen() {
    if (!mounted) return null;
    final scroll = _scroll;
    final pixels = scroll != null && scroll.hasPixels ? scroll.pixels : 0.0;
    var rect = _rect;
    if (rect == null) {
      final box = context.findRenderObject();
      final navigator = Navigator.maybeOf(context)?.context.findRenderObject();
      final window = _room?._window();
      if (box is! RenderBox ||
          !box.attached ||
          !box.hasSize ||
          window == null) {
        return null;
      }
      // A page over the whole app has no navigator (the app lock, DSN-054).
      final inside = navigator is RenderBox ? navigator : window;
      final page = _pageBox() ?? inside;
      final at = !identical(inside, window) && _holds(inside, window)
          ? box.localToGlobal(Offset.zero, ancestor: window)
          : box.localToGlobal(Offset.zero, ancestor: page) +
                inside.localToGlobal(Offset.zero, ancestor: window);
      rect = _rect = at & box.size;
      _at = pixels;
    }
    // Scrolled out of the window it stays just above it.
    final dy = (_at - pixels).clamp(
      -rect.bottom - rect.height * .04,
      double.infinity,
    );
    return rect.shift(Offset(0, dy));
  }

  /// The box of the page's own backdrop, inside its transition.
  RenderBox? _pageBox() {
    final state = context.findAncestorStateOfType<_KRoomBackdropState>();
    if (state == null || state._own != null) return null;
    return state._paintBox();
  }

  @override
  void dispose() {
    _scroll?.removeListener(_onScroll);
    final room = _room;
    // The tree is locked: the room changes after the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => room?._remove(this));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
