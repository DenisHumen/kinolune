// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:pa_design/pa_design.dart'
    show PaDrop, PaGlass, PaGlassDrops, PaGlassLevel, PaMotion;

import '../l10n/pa_player_strings.dart';
import '../ui/focus_button.dart';
import '../ui/min_tap_target.dart';
import '../ui/player_glyphs.dart';
import '../ui/tokens.dart';
import 'player_bar_strings.dart';

/// How the player bar is laid out (DSN-047).
enum PlayerBarLayout {
  /// A computer: volume left, transport in the middle, the rest right.
  desktop,

  /// A tablet or a phone on its side: the same bar without the volume,
  /// which has keys of its own on the device.
  touch,

  /// A phone upright: one row for the thumb; the rarely used buttons move
  /// to the top of the screen.
  phone,

  /// A TV: the touch bar, read and aimed at from the sofa.
  tv;

  /// The layout for a window of [size].
  static PlayerBarLayout of(
    Size size, {
    required bool tv,
    required bool desktop,
  }) {
    if (tv) return PlayerBarLayout.tv;
    // BUG-274: a computer has up to five buttons on the right (subtitles,
    // settings, mini window, full screen, chapters); below these widths they
    // do not fit beside the middle.
    if (size.width < (desktop ? 608 : 600)) return PlayerBarLayout.phone;
    return desktop && size.width >= 800
        ? PlayerBarLayout.desktop
        : PlayerBarLayout.touch;
  }

  /// Everything on the bar grows with it.
  double get scale => this == PlayerBarLayout.tv ? 1.3 : 1;

  double get maxWidth => switch (this) {
    PlayerBarLayout.desktop => 1360,
    PlayerBarLayout.touch => 1100,
    PlayerBarLayout.phone => 560,
    PlayerBarLayout.tv => 1720,
  };

  /// Space around the bar: it floats over the picture.
  EdgeInsets margin(Size size) => switch (this) {
    PlayerBarLayout.phone => const EdgeInsets.fromLTRB(12, 0, 12, 12),
    PlayerBarLayout.touch => EdgeInsets.fromLTRB(
      24,
      0,
      24,
      size.height < 480 ? 10 : 28,
    ),
    PlayerBarLayout.desktop => const EdgeInsets.fromLTRB(32, 0, 32, 14),
    PlayerBarLayout.tv => EdgeInsets.fromLTRB(
      size.width * .05,
      0,
      size.width * .05,
      size.height * .04,
    ),
  };
}

/// The material of the small plates that belong to a player (cast, remote,
/// achievements): nearly black in the palette's deepest tone, so white signs
/// read on any picture, over glass where the device has it. The edge is the
/// glass's own (DSN-053).
class PlayerBarSurface extends StatelessWidget {
  const PlayerBarSurface({super.key, required this.radius});

  final double radius;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    return PaGlass(
      level: PaGlassLevel.thin,
      borderRadius: shape,
      child: SizedBox.expand(
        child: Padding(
          padding: const EdgeInsets.all(1.5),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: PaTokens.sunken.withValues(alpha: .66),
              borderRadius: BorderRadius.circular(radius - 1.5),
            ),
          ),
        ),
      ),
    );
  }
}

/// The controls of the player as drops of dark glass over the picture
/// (DSN-053): what sets the sound or the text on the left, the transport in
/// the middle, the rest on the right. They come out of one drop — the play
/// button: it widens into the transport, and the side drops bud off it and
/// tear away; hiding runs the same way back. One spring, so a touch in the
/// middle of the movement turns it round. With Reduce Motion they are there
/// or not there.
class PlayerBarRow extends StatefulWidget {
  const PlayerBarRow({
    super.key,
    required this.layout,
    required this.transport,
    this.volume,
    this.leading = const [],
    this.trailing = const [],
    this.visible = true,
    this.bare = false,
  });

  final PlayerBarLayout layout;

  /// Play alone, without its glass: a long pause on a TV (DSN-068).
  final bool bare;

  /// Previous, back, play, forward, next.
  final List<Widget> transport;
  final Widget? volume;
  final List<Widget> leading;
  final List<Widget> trailing;

  /// The controls are shown.
  final bool visible;

  @override
  State<PlayerBarRow> createState() => _PlayerBarRowState();
}

class _PlayerBarRowState extends State<PlayerBarRow>
    with SingleTickerProviderStateMixin {
  late final _t = AnimationController.unbounded(vsync: this);
  final _box = GlobalKey();
  final _groups = [GlobalKey(), GlobalKey(), GlobalKey()];

  /// Where the three groups stand in the row, measured after layout.
  List<Rect?> _rects = const [null, null, null];

  static final _show = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 150,
    ratio: .82,
  );
  static final _hide = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 330,
    ratio: 1,
  );

  @override
  void initState() {
    super.initState();
    // A film opens with its controls in place: they grow only when they
    // come back.
    if (widget.visible) _t.value = 1;
  }

  @override
  void didUpdateWidget(PlayerBarRow old) {
    super.didUpdateWidget(old);
    if (old.visible != widget.visible) _go();
  }

  void _go() {
    final to = widget.visible ? 1.0 : 0.0;
    if (PaMotion.of(context).reduceMotion) {
      _t.value = to;
      return;
    }
    _t.animateWith(
      SpringSimulation(
        widget.visible ? _show : _hide,
        _t.value,
        to,
        _t.velocity,
        snapToEnd: true,
      ),
    );
  }

  void _measure() {
    if (!mounted) return;
    final box = _box.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    // Less than any button: only the margins of a side whose buttons are all
    // away. No glass is drawn round nothing (BUG-435).
    final least = 16 * widget.layout.scale;
    final rects = [
      for (final k in _groups)
        switch (k.currentContext?.findRenderObject()) {
          final RenderBox b when b.hasSize && b.size.width > least =>
            b.localToGlobal(Offset.zero, ancestor: box) & b.size,
          _ => null,
        },
    ];
    if (!listEquals(rects, _rects)) setState(() => _rects = rects);
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  static double _phase(double t, double from, double to) =>
      Curves.easeOutCubic.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final layout = widget.layout;
    final phone = layout == PlayerBarLayout.phone;
    final gap = SizedBox(width: phone ? 0 : 4 * layout.scale);
    final pad = 4.0 * layout.scale;
    List<Widget> spaced(List<Widget> list) => [
      for (final (i, w) in list.indexed) ...[if (i > 0) gap, w],
    ];
    Widget group(List<Widget> children, {double? padding, Key? key}) => Padding(
      key: key,
      padding: EdgeInsets.all(children.isEmpty ? 0 : padding ?? pad),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
    // A side with more buttons than fit (TV mode with large text) gets
    // smaller ones; the drop is measured round what is drawn.
    Widget fitted(Widget child) =>
        phone ? child : FittedBox(fit: BoxFit.scaleDown, child: child);
    return AnimatedBuilder(
      animation: _t,
      builder: (context, _) {
        final t = _t.value;
        final wide = _phase(t, 0, .62);
        final sides = Curves.easeInOutCubic.transform(
          ((t - .3) / .7).clamp(0.0, 1.0),
        );
        final mid = widget.transport.length ~/ 2;
        final signs = ((wide - .6) / .4).clamp(0.0, 1.0);
        final drops = _drops(t, wide, sides);
        // The signs travel with the glass they stand on.
        Offset ride(int i) {
          final rest = _rects[i];
          final centre = _rects[1];
          if (rest == null || centre == null || sides >= 1) return Offset.zero;
          final at = _side(rest, centre, sides, left: i == 0);
          return Offset(at.center.dx - rest.center.dx, 0);
        }

        final sideSigns = ((sides - .3) / .5).clamp(0.0, 1.0);
        final start = Transform.translate(
          key: _groups[0],
          offset: ride(0),
          // A button is pressed where it will stand.
          transformHitTests: false,
          child: Opacity(
            opacity: widget.bare ? 0 : sideSigns,
            child: fitted(
              group([
                ?widget.volume,
                ...spaced(widget.leading),
              ], padding: phone ? 0 : null),
            ),
          ),
        );
        final centre = group(key: _groups[1], [
          for (final (i, w) in widget.transport.indexed) ...[
            if (i > 0) gap,
            if (i == mid)
              Opacity(opacity: (t * 3).clamp(0.0, 1.0), child: w)
            else
              Opacity(
                opacity: widget.bare ? 0 : signs,
                child: Transform.translate(
                  offset: Offset((mid - i) * 22 * (1 - wide), 0),
                  child: w,
                ),
              ),
          ],
        ]);
        final end = Transform.translate(
          key: _groups[2],
          offset: ride(2),
          transformHitTests: false,
          child: Opacity(
            opacity: widget.bare ? 0 : sideSigns,
            child: fitted(
              group(spaced(widget.trailing), padding: phone ? 0 : null),
            ),
          ),
        );
        final row = phone
            ? Row(
                key: const ValueKey('osd-transport'),
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [start, centre, end],
              )
            // Both sides take the same width, so play stands in the middle
            // of the window whatever is left and right of it.
            : Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: start,
                    ),
                  ),
                  KeyedSubtree(
                    key: const ValueKey('osd-transport'),
                    child: centre,
                  ),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: end,
                    ),
                  ),
                ],
              );
        return Stack(
          key: _box,
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: PaGlassDrops(
                key: const ValueKey('osd-bar'),
                // The necks are long while the drops part, gone at rest.
                blend: 5 + 38 * layout.scale * (1 - sides),
                presence: widget.bare ? 0 : (t * 2.6).clamp(0.0, 1.0),
                drops: drops,
              ),
            ),
            row,
          ],
        );
      },
    );
  }

  /// A side drop on its way from inside the end of the transport to [to].
  static Rect _side(Rect to, Rect centre, double t, {required bool left}) {
    final r = math.min(to.height, centre.height);
    final from = Rect.fromCenter(
      center: Offset(
        left ? centre.left + r * .7 : centre.right - r * .7,
        centre.center.dy,
      ),
      width: r * .7,
      height: r * .7,
    );
    return Rect.lerp(from, to, t)!;
  }

  /// The three drops at this point of the movement.
  List<PaDrop> _drops(double t, double wide, double sides) {
    final centre = _rects[1];
    if (centre == null || t <= .01) return const [];
    final h = centre.height;
    final seed = Rect.fromCenter(
      center: centre.center,
      width: h * (.55 + .45 * wide),
      height: h * (.55 + .45 * wide),
    );
    final body = Rect.lerp(seed, centre, wide)!;

    return [
      PaDrop.capsule(body),
      if (_rects[0] case final to? when sides > 0)
        PaDrop.capsule(_side(to, centre, sides, left: true)),
      if (_rects[2] case final to? when sides > 0)
        PaDrop.capsule(_side(to, centre, sides, left: false)),
    ];
  }
}

/// One of the transport buttons, in the sizes of the bar.
FocusIconButton transportButton(
  PlayerBarLayout layout,
  PlayerGlyph glyph, {
  Key? key,
  required String tooltip,
  required VoidCallback? onPressed,
  String? label,
  FocusNode? focusNode,
  double? progress,
  double scale = 1,
}) {
  final main = glyph == PlayerGlyph.play || glyph == PlayerGlyph.pause;
  final skip = glyph == PlayerGlyph.back || glyph == PlayerGlyph.forward;
  return FocusIconButton(
    key: key,
    glyph: glyph,
    glyphLabel: label,
    tooltip: tooltip,
    onPressed: onPressed,
    focusNode: focusNode,
    ring: main,
    progress: progress,
    size: (main ? 56 : 48) * layout.scale * scale,
    iconSize: (main ? 30 : (skip ? 30 : 23)) * layout.scale * scale,
  );
}

/// One of the quieter buttons at the sides of the bar.
FocusIconButton sideButton(
  PlayerBarLayout layout, {
  Key? key,
  IconData? icon,
  PlayerGlyph? glyph,
  required String tooltip,
  required VoidCallback? onPressed,
  bool active = false,
  FocusNode? focusNode,
  double scale = 1,
}) => FocusIconButton(
  key: key,
  icon: icon,
  glyph: glyph,
  tooltip: tooltip,
  onPressed: onPressed,
  active: active,
  focusNode: focusNode,
  size: 44 * layout.scale * scale,
  iconSize: 24 * layout.scale * scale,
);

/// Volume on the bar of a computer: the speaker mutes, the line sets.
class PlayerVolume extends StatefulWidget {
  const PlayerVolume({
    super.key,
    required this.volume,
    required this.onChanged,
    required this.onMute,
  });

  /// 0..100.
  final double volume;
  final ValueChanged<double> onChanged;
  final VoidCallback onMute;

  @override
  State<PlayerVolume> createState() => _PlayerVolumeState();
}

class _PlayerVolumeState extends State<PlayerVolume> {
  bool _hot = false;

  static const _width = 104.0;
  static const _knob = Size(20, 14);

  void _set(Offset local) => widget.onChanged(
    ((local.dx - _knob.width / 2) / (_width - _knob.width)).clamp(0.0, 1.0) *
        100,
  );

  void _step(double by) =>
      widget.onChanged((widget.volume + by).clamp(0.0, 100.0));

  @override
  Widget build(BuildContext context) {
    final l = PlayerBarStrings.of(context);
    final value = (widget.volume / 100).clamp(0.0, 1.0);
    final motion = PaMotion.of(context);
    return Row(
      key: const ValueKey('osd-volume'),
      mainAxisSize: MainAxisSize.min,
      children: [
        FocusIconButton(
          key: const ValueKey('osd-mute'),
          icon: value == 0
              ? Icons.volume_off_rounded
              : value < .5
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded,
          tooltip: value == 0 ? l.unmute : l.mute,
          size: 44,
          iconSize: 24,
          onPressed: widget.onMute,
        ),
        Semantics(
          // BUG-211: its own node, or the title of the film joins the label.
          container: true,
          slider: true,
          label: PaPlayerStrings.of(context).volume,
          value: '${(value * 100).round()} %',
          increasedValue: '${(value * 100 + 5).clamp(0, 100).round()} %',
          decreasedValue: '${(value * 100 - 5).clamp(0, 100).round()} %',
          onIncrease: () => _step(5),
          onDecrease: () => _step(-5),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hot = true),
            onExit: (_) => setState(() => _hot = false),
            child: MinTapTarget(
              child: GestureDetector(
                key: const ValueKey('osd-volume-line'),
                behavior: HitTestBehavior.opaque,
                // The slider above speaks for it.
                excludeFromSemantics: true,
                onTapDown: (d) => _set(d.localPosition),
                onHorizontalDragUpdate: (d) => _set(d.localPosition),
                child: SizedBox(
                  width: _width,
                  height: 28,
                  child: Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      _line(_width, PaTokens.track),
                      _line(
                        _knob.width / 2 + (_width - _knob.width) * value,
                        PaTokens.text,
                      ),
                      Positioned(
                        left: (_width - _knob.width) * value,
                        child: AnimatedScale(
                          scale: _hot ? 1 : .84,
                          duration: motion.instant,
                          child: Container(
                            width: _knob.width,
                            height: _knob.height,
                            decoration: BoxDecoration(
                              color: PaTokens.text,
                              borderRadius: BorderRadius.circular(_knob.height),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _line(double width, Color color) => Container(
    width: width,
    height: 5,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(5),
    ),
  );
}

/// Tells the height of the bar with the space under it, so that what stands
/// over the picture stands above the bar: its height depends on the layout
/// and on the text size (BUG-288).
class PlayerBarHeight extends SingleChildRenderObjectWidget {
  const PlayerBarHeight({super.key, required this.height, super.child});

  final ValueNotifier<double?> height;

  @override
  RenderPlayerBarHeight createRenderObject(BuildContext context) =>
      RenderPlayerBarHeight(height);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderPlayerBarHeight renderObject,
  ) => renderObject.height = height;
}

class RenderPlayerBarHeight extends RenderProxyBox {
  RenderPlayerBarHeight(this.height);

  ValueNotifier<double?> height;

  @override
  void performLayout() {
    super.performLayout();
    final now = size.height;
    if (now == height.value) return;
    // Its listeners build: not during layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) height.value = now;
    });
  }
}
