// SPDX-License-Identifier: MPL-2.0
//
// The glass moon as the lamp of a page that has no film yet (DSN-054): the
// first run, an empty Home, Kinolune+. One object, one sentence, one action.
//
// - [MoonLamp]: the crescent, and its cold light on the page round it.
// - [MoonFlight]: the same moon on the next step of a flow. It is one object
//   that travels, not a second picture: the words change, the lamp moves.
// - [MoonPage]: the whole empty page. Under each other where there is height,
//   side by side where there is only width (a TV with a row above it).

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../theme/kinolune_theme.dart';
import 'art_room.dart';

/// The light of the moon: the cold side of the spectral edge, half way to
/// white.
final Color moonlight = Color.lerp(
  PaTokens.spectralOuter,
  PaTokens.spectralCore,
  .38,
)!;

/// The crescent, lighting the page.
class MoonLamp extends StatelessWidget {
  const MoonLamp({
    super.key,
    required this.size,
    this.rise = false,
    this.seeking = false,
    this.place,
  });

  final double size;

  /// The light comes up once.
  final bool rise;

  /// Something is being looked for.
  final bool seeking;

  /// See [ColourRoomSource.place].
  final Object? place;

  @override
  Widget build(BuildContext context) => ColourRoomSource(
    colour: moonlight,
    place: place,
    child: PaCrescent(size: size, rise: rise, seeking: seeking),
  );
}

/// Carries [child] from where it was drawn last to where it stands now. Give
/// it a [GlobalKey] and put it into another place of the tree: it goes there
/// from the place it is seen at, also half way through an earlier flight.
/// Under Reduce Motion it is simply there.
class MoonFlight extends StatefulWidget {
  const MoonFlight({super.key, required this.leg, required this.child});

  /// Another value is another flight. A change of the window's size is none:
  /// the moon keeps to its place.
  final Object leg;
  final Widget child;

  static const duration = Duration(milliseconds: 720);

  @override
  State<MoonFlight> createState() => _MoonFlightState();
}

class _MoonFlightState extends State<MoonFlight>
    with SingleTickerProviderStateMixin {
  late final _t = AnimationController(
    vsync: this,
    duration: MoonFlight.duration,
    value: 1,
  );

  @override
  void didUpdateWidget(MoonFlight old) {
    super.didUpdateWidget(old);
    if (old.leg == widget.leg || PaMotion.of(context).reduceMotion) return;
    _t.forward(from: 0);
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _Flight(t: _t, leg: widget.leg, child: widget.child);
}

class _Flight extends SingleChildRenderObjectWidget {
  const _Flight({required this.t, required this.leg, super.child});

  final Animation<double> t;
  final Object leg;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFlight(t, leg);

  @override
  void updateRenderObject(BuildContext context, _RenderFlight r) => r.leg = leg;
}

/// Works the place out while painting, when the page is laid out: there is
/// no frame in which the moon is already at its new place.
class _RenderFlight extends RenderProxyBox {
  _RenderFlight(this._t, this._leg);

  final Animation<double> _t;
  Object _leg;
  set leg(Object v) {
    if (v == _leg) return;
    _leg = v;
    _from = _seen;
    markNeedsPaint();
  }

  /// Where it set out from and where it was drawn last, in the view.
  Rect? _from, _seen;

  static final _ease = Curves.easeInOutCubicEmphasized;

  @override
  bool get alwaysNeedsCompositing => false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _t.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _t.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    final to = localToGlobal(Offset.zero) & size;
    final from = _from;
    if (from == null || _t.value >= 1) {
      _seen = to;
      layer = null;
      super.paint(context, offset);
      return;
    }
    final at = Rect.lerp(from, to, _ease.transform(_t.value))!;
    _seen = at;
    final scale = at.width / to.width;
    final shift = at.topLeft - to.topLeft;
    layer = context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.translationValues(shift.dx, shift.dy, 0)
        ..scaleByDouble(scale, scale, 1, 1),
      super.paint,
      oldLayer: layer is TransformLayer ? layer! as TransformLayer : null,
    );
  }
}

/// A page that waits for the user: the moon, one sentence, one action.
class MoonPage extends StatelessWidget {
  const MoonPage({
    super.key,
    required this.title,
    this.message,
    this.action,
    this.seeking = false,
    this.rise = true,
    this.wordsRoom = 290,
  });

  /// What the words and the actions need: the moon gives way to them.
  final double wordsRoom;

  final String title;
  final String? message;
  final Widget? action;
  final bool seeking;
  final bool rise;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final insets = MediaQuery.paddingOf(context);
        final room = box.maxHeight - insets.bottom;
        final large = MediaQuery.textScalerOf(context).scale(16) / 16 > 1.35;
        // A TV has the words at the left and the moon at the right, 480 of
        // 1920 (docs/design/tv-mode.md 10.13).
        final beside = d.isTv
            ? box.maxWidth > 620
            : box.maxWidth > 620 && room < 430;
        final moon = beside && d.isTv
            ? math.min(room * .82, 240.0).clamp(96.0, 240.0)
            : beside
            ? math.min(room * .82, box.maxWidth * .3).clamp(96.0, 260.0)
            // What the words need stays theirs: the action is in sight.
            : math
                  .min(
                    math.min(room * (large ? .18 : .40), room - wordsRoom),
                    box.maxWidth * .62,
                  )
                  .clamp(88.0, 300.0);
        final words = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: beside
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: theme.textTheme.headlineLarge,
                textAlign: beside ? TextAlign.start : TextAlign.center,
              ),
            ),
            if (message case final m?) ...[
              const SizedBox(height: 8),
              Text(
                m,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: KColors.textSecondary,
                ),
                textAlign: beside ? TextAlign.start : TextAlign.center,
              ),
            ],
            if (action case final a?) ...[
              SizedBox(height: d.isTv ? 20 : 24),
              a,
            ],
          ],
        );
        final lamp = MoonLamp(size: moon, rise: rise, seeking: seeking);
        return Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              beside ? 8 : 16,
              d.pageInsets.right,
              (beside ? 8 : 24) + insets.bottom,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                // A TV: from one margin of the page to the other.
                maxWidth: d.isTv && beside
                    ? double.infinity
                    : (beside ? 860 : 520),
              ),
              child: beside
                  ? Row(
                      mainAxisSize: d.isTv
                          ? MainAxisSize.max
                          : MainAxisSize.min,
                      children: [
                        if (!d.isTv) ...[lamp, SizedBox(width: moon * .16)],
                        if (d.isTv) ...[
                          Expanded(child: words),
                          SizedBox(width: moon * .24),
                          lamp,
                          SizedBox(width: moon * .24),
                        ] else
                          Flexible(child: words),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        lamp,
                        SizedBox(height: moon * .06),
                        words,
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}
