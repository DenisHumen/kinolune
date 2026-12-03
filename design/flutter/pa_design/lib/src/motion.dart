// SPDX-License-Identifier: MPL-2.0
//
// Motion primitives of the redesign groundwork (DSN-025, docs/design/
// palette-v2.md): every duration, curve and spring comes from the generated
// motion tokens (PaMotionTokens) through PaMotion.of(context), which also
// applies Reduce Motion — the OS flag (MediaQuery.disableAnimations) or-ed
// with the app's own setting (PaMotionSettings.reduceMotion). With Reduce
// Motion every motion duration is zero and there is no focus scale, parallax
// or tilt; delays that are not motion (the 3 s preview delay) stay.
//
// Widgets built on it: PaAnimatedSwap (debounced crossfade for art),
// PaSpringScale (focus / hover scale on the focus spring) and PaHero with a
// shared PaHeroTag («poster → page»). Screens are not migrated here; that is
// DSN-013/DSN-020.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import 'tokens.g.dart';

/// Ambient motion settings for the subtree: which token set is used and the
/// app's own «Reduce motion» setting.
///
/// The app puts one above its screens. Without it [PaMotion.of] uses
/// [PaMotionTokens.standard] and only the OS flag.
class PaMotionSettings extends InheritedWidget {
  /// Settings for [child].
  const PaMotionSettings({
    super.key,
    this.tokens = PaMotionTokens.standard,
    this.reduceMotion = false,
    required super.child,
  });

  /// The motion tokens in effect (a redesign or a test may swap them).
  final PaMotionTokens tokens;

  /// The app's «Reduce motion» setting; or-ed with the OS one.
  final bool reduceMotion;

  /// The closest settings, or null.
  static PaMotionSettings? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaMotionSettings>();

  @override
  bool updateShouldNotify(PaMotionSettings old) =>
      !identical(tokens, old.tokens) || reduceMotion != old.reduceMotion;
}

/// Motion in effect for a subtree: the tokens with Reduce Motion applied.
///
/// Use the getters instead of the raw tokens: under Reduce Motion every
/// duration is [Duration.zero], [scale] returns 1 and [offset] returns 0.
@immutable
class PaMotion {
  /// Motion from [tokens]; [reduceMotion] zeroes every animation.
  const PaMotion({
    this.tokens = PaMotionTokens.standard,
    this.reduceMotion = false,
  });

  /// Motion for [context]: tokens from the closest [PaMotionSettings]
  /// (or [PaMotionTokens.standard]), Reduce Motion from the OS flag or the
  /// app setting.
  static PaMotion of(BuildContext context) {
    final s = PaMotionSettings.maybeOf(context);
    final os = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return PaMotion(
      tokens: s?.tokens ?? PaMotionTokens.standard,
      reduceMotion: os || (s?.reduceMotion ?? false),
    );
  }

  /// The raw tokens (without Reduce Motion applied).
  final PaMotionTokens tokens;

  /// OS or app «Reduce motion».
  final bool reduceMotion;

  /// [d], or zero under Reduce Motion.
  Duration duration(Duration d) => reduceMotion ? Duration.zero : d;

  /// [t] with its duration and delay zeroed under Reduce Motion.
  PaTransition transition(PaTransition t) => reduceMotion
      ? PaTransition(
          duration: Duration.zero,
          delay: Duration.zero,
          curve: t.curve,
        )
      : t;

  /// A focus or hover scale factor; 1 (no scale) under Reduce Motion.
  double scale(double factor) => reduceMotion ? 1 : factor;

  /// A parallax or tilt offset; 0 under Reduce Motion.
  double offset(double value) => reduceMotion ? 0 : value;

  // Duration scale.
  /// `motion.duration.instant`
  Duration get instant => duration(tokens.durationInstant);

  /// `motion.duration.fast`
  Duration get fast => duration(tokens.durationFast);

  /// `motion.duration.normal`
  Duration get normal => duration(tokens.durationNormal);

  /// `motion.duration.slow`
  Duration get slow => duration(tokens.durationSlow);

  // Curves (not affected by Reduce Motion: the durations are).
  /// `motion.curve.standard`
  Curve get standard => tokens.curveStandard;

  /// `motion.curve.emphasized`
  Curve get emphasized => tokens.curveEmphasized;

  /// `motion.curve.decelerate`
  Curve get decelerate => tokens.curveDecelerate;

  /// `motion.curve.accelerate`
  Curve get accelerate => tokens.curveAccelerate;

  // Named transitions.
  /// `motion.press`
  PaTransition get press => transition(tokens.press);

  /// `motion.page`
  PaTransition get page => transition(tokens.page);

  /// `motion.osd`
  PaTransition get osd => transition(tokens.osd);

  /// `motion.hero`
  PaTransition get hero => transition(tokens.hero);

  /// `motion.crossfade-art`
  PaTransition get crossfadeArt => transition(tokens.crossfadeArt);

  /// `motion.crossfade-debounce`
  Duration get crossfadeDebounce => duration(tokens.crossfadeDebounce);

  /// `motion.preview.delay`: hover or focus held this long opens the
  /// preview popup. A delay, not motion: Reduce Motion keeps it.
  Duration get previewDelay => tokens.previewDelay;

  /// `motion.preview.in`
  PaTransition get previewIn => transition(tokens.previewIn);

  /// `motion.preview.out`
  PaTransition get previewOut => transition(tokens.previewOut);

  /// `motion.dim.transition`: neighbours greying out (0.5 s ease-in);
  /// instant under Reduce Motion (palette-v2: «мгновенным, но мягким»).
  PaTransition get dim => transition(tokens.dimTransition);

  /// `motion.dim.saturation`: saturation left to dimmed neighbours.
  double get dimSaturation => tokens.dimSaturation;

  /// `motion.dim.brightness`: brightness left to dimmed neighbours.
  double get dimBrightness => tokens.dimBrightness;

  /// `motion.count.roll`: a rolling number (TWI-044).
  PaTransition get countRoll => transition(tokens.countRoll);

  /// `motion.focus.out-duration`
  Duration get focusOut => duration(tokens.focusOutDuration);

  /// The focus spring: `motion.focus.response` (period) and
  /// `motion.focus.damping` (damping ratio), unit mass.
  SpringDescription get focusSpring {
    final response = tokens.focusResponse.inMicroseconds / 1e6;
    final period = response <= 0 ? 1e-3 : response;
    final stiffness = math.pow(2 * math.pi / period, 2).toDouble();
    return SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: stiffness,
      ratio: tokens.focusDamping,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PaMotion &&
      identical(other.tokens, tokens) &&
      other.reduceMotion == reduceMotion;

  @override
  int get hashCode => Object.hash(identityHashCode(tokens), reduceMotion);
}

/// A crossfade between children for art (backdrops, posters): a new child
/// (a different key or type) waits `motion.crossfade-debounce` so quick
/// focus moves do not start a fade per card, then fades over
/// `motion.crossfade-art`. Reduce Motion: swapped at once.
class PaAnimatedSwap extends StatefulWidget {
  /// Crossfades to [child] whenever its key or type changes.
  const PaAnimatedSwap(
      {super.key, required this.child, this.fit = StackFit.loose});

  /// The current art. Give it a key that changes with the content.
  final Widget child;

  /// How the outgoing and incoming children are laid out on each other.
  final StackFit fit;

  @override
  State<PaAnimatedSwap> createState() => _PaAnimatedSwapState();
}

class _PaAnimatedSwapState extends State<PaAnimatedSwap> {
  late Widget _shown = widget.child;
  Timer? _debounce;

  @override
  void didUpdateWidget(PaAnimatedSwap old) {
    super.didUpdateWidget(old);
    if (Widget.canUpdate(_shown, widget.child)) {
      // Same content (or a pending change was reverted): update in place.
      _debounce?.cancel();
      _debounce = null;
      _shown = widget.child;
      return;
    }
    final wait = PaMotion.of(context).crossfadeDebounce;
    _debounce?.cancel();
    if (wait == Duration.zero) {
      _shown = widget.child;
      return;
    }
    _debounce = Timer(wait, () {
      if (mounted) setState(() => _shown = widget.child);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = PaMotion.of(context).crossfadeArt;
    return AnimatedSwitcher(
      duration: t.duration,
      switchInCurve: t.curve,
      switchOutCurve: t.curve,
      // No key on the fade (the default builder keys it by the child's
      // key): content shown again while its old copy still fades out
      // (A → B → A) gets its own entry instead of a duplicate key (UI-060).
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.center,
        fit: widget.fit,
        children: [...previous, if (current != null) current],
      ),
      child: _shown,
    );
  }
}

/// Scales [child] up while [active] (focus, hover) on the focus spring
/// (`motion.focus.*`) and back down over `motion.focus.out-duration`.
/// Reduce Motion: no scale at all.
class PaSpringScale extends StatefulWidget {
  /// Scales [child] to [scale] while [active].
  const PaSpringScale({
    super.key,
    required this.active,
    required this.child,
    this.scale = PaTokens.focusScaleHover,
    this.alignment = Alignment.center,
  });

  /// Focused or hovered.
  final bool active;

  /// The scale while [active], e.g. [PaTokens.focusScalePoster].
  final double scale;

  /// The fixed point of the scale.
  final Alignment alignment;

  final Widget child;

  @override
  State<PaSpringScale> createState() => _PaSpringScaleState();
}

class _PaSpringScaleState extends State<PaSpringScale>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );
  PaMotion? _motion;

  double get _target => widget.active ? _motion!.scale(widget.scale) : 1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final m = PaMotion.of(context);
    final first = _motion == null;
    _motion = m;
    if (first) {
      _c.value = _target;
    } else {
      _go();
    }
  }

  @override
  void didUpdateWidget(PaSpringScale old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active || old.scale != widget.scale) _go();
  }

  void _go() {
    final m = _motion!;
    final target = _target;
    if (_c.value == target && !_c.isAnimating) return;
    if (m.reduceMotion) {
      _c.value = target;
      return;
    }
    if (widget.active) {
      _c.animateWith(
        SpringSimulation(m.focusSpring, _c.value, target, _c.velocity),
      );
    } else {
      _c.animateTo(target, duration: m.focusOut, curve: m.decelerate);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        child: widget.child,
        builder: (context, child) => Transform.scale(
          key: const ValueKey('pa-spring-scale'),
          scale: _c.value,
          alignment: widget.alignment,
          child: child,
        ),
      );
}

/// The one hero tag shared by a card and the page it opens («poster →
/// page», `motion.hero`), so every screen pairs them the same way.
@immutable
class PaHeroTag {
  /// The poster (or cover) of [id] on a card and on its page.
  const PaHeroTag.poster(this.id) : kind = 'poster';

  /// The backdrop of [id].
  const PaHeroTag.backdrop(this.id) : kind = 'backdrop';

  /// What the tag flies: `poster` or `backdrop`.
  final String kind;

  /// Stable id of the item (catalog id, Twitch login, …).
  final String id;

  @override
  bool operator ==(Object other) =>
      other is PaHeroTag && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => 'PaHeroTag.$kind($id)';
}

/// A [Hero] with a [PaHeroTag]: flies between routes with the
/// `motion.hero` curve; Reduce Motion turns the flight off (the page just
/// appears with its route transition).
class PaHero extends StatelessWidget {
  /// Flies [child] under [tag].
  const PaHero({super.key, required this.tag, required this.child});

  final PaHeroTag tag;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final m = PaMotion.of(context);
    return HeroMode(
      enabled: !m.reduceMotion,
      child: Hero(
        tag: tag,
        createRectTween: (a, b) => _CurvedRectTween(a, b, m.hero.curve),
        child: child,
      ),
    );
  }
}

class _CurvedRectTween extends RectTween {
  _CurvedRectTween(Rect? begin, Rect? end, this.curve)
      : super(begin: begin, end: end);

  final Curve curve;

  @override
  Rect? lerp(double t) => super.lerp(curve.transform(t));
}
