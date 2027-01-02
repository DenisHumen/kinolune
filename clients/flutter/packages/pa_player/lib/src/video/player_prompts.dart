// SPDX-License-Identifier: MPL-2.0
//
// What the player asks or says over the film (DSN-054): «Skip intro», the
// next episode, «Are you still watching?», a file that does not play, no
// player engine. One material (the glass of the controls), one white action
// with the lens and the ring of light; the ring counts the seconds down.
// They stand above the controls, by the measured height of these.

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlass, PaGlassLevel, PaMoonRing, PaMotion;

import '../ui/focus_look.dart';
import '../ui/min_tap_target.dart';
import '../ui/tokens.dart';

/// A capsule of the player: the white one is the action, the others are a
/// lighter place on the glass. White is also the focus of a remote.
class PromptButton extends StatefulWidget {
  const PromptButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = false,
    this.progress,
    this.autofocus = false,
    this.takesFocus = false,
    this.focusNode,
  });

  /// Takes the focus from what had it when it appears: the controls under
  /// an error are gone, OK must not go to them.
  final bool takesFocus;

  final String label;
  final VoidCallback? onPressed;

  /// Of the [primary] one: the sign in its lens.
  final IconData? icon;
  final bool primary;

  /// 0..1: the ring round the lens runs that far.
  final double? progress;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  State<PromptButton> createState() => _PromptButtonState();
}

class _PromptButtonState extends State<PromptButton> {
  bool _focused = false;
  bool _hovered = false;
  FocusNode? _own;

  FocusNode? get _node =>
      widget.focusNode ?? (widget.takesFocus ? _own ??= FocusNode() : null);

  @override
  void initState() {
    super.initState();
    if (!widget.takesFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node?.requestFocus();
    });
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    // Drawn while keys or a remote lead, not after a tap.
    final focused = _focused && PlayerFocusLook.of(context);
    final white = widget.primary || focused;
    final ink = white ? PaTokens.focusLabel : PaTokens.text;
    final lens = widget.primary && widget.icon != null;
    return MinTapTarget(
      child: Semantics(
        button: true,
        enabled: widget.onPressed != null,
        focusable: widget.onPressed != null,
        focused: focused,
        label: widget.label,
        excludeSemantics: true,
        onTap: widget.onPressed,
        child: FocusableActionDetector(
          focusNode: _node,
          autofocus: widget.autofocus,
          enabled: widget.onPressed != null,
          mouseCursor: SystemMouseCursors.click,
          onShowHoverHighlight: (v) => setState(() => _hovered = v),
          onFocusChange: (v) => setState(() => _focused = v),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onPressed?.call();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: AnimatedScale(
              scale: focused ? motion.scale(1.05) : 1,
              duration: motion.fast,
              child: AnimatedContainer(
                duration: motion.fast,
                constraints: const BoxConstraints(minHeight: 48),
                // The line of the focus stands off the capsule: white on
                // white would not be seen.
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(99),
                  border: widget.primary && focused
                      ? Border.all(color: PaTokens.sunken, width: 2)
                      : null,
                ),
                decoration: BoxDecoration(
                  color: white
                      ? PaTokens.focusRing
                      : PaTokens.text.withValues(alpha: _hovered ? .2 : .12),
                  borderRadius: BorderRadius.circular(99),
                  boxShadow: widget.primary && focused
                      ? [
                          BoxShadow(
                            color: PaTokens.focusRing,
                            spreadRadius: 2.5,
                          ),
                        ]
                      : null,
                ),
                padding: EdgeInsetsDirectional.fromSTEB(
                  lens ? 6 : 20,
                  6,
                  20,
                  6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (lens) ...[
                      SizedBox.square(
                        dimension: 36,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: PaTokens.sunken,
                          ),
                          child: PaMoonRing(
                            active: _hovered || focused,
                            progress: widget.progress,
                            inset: 2.5,
                            scale: .8,
                            child: Center(
                              child: Icon(
                                widget.icon,
                                size: 20,
                                color: PaTokens.text,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Flexible(
                      child: Text(
                        widget.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: ink,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0,
                              height: 1.2,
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
    );
  }
}

/// A thing that comes out of the edge it stands at and is there at once with
/// Reduce Motion. Glass has nothing to refract inside a fading layer, so it
/// moves and does not fade.
class PromptEntrance extends StatelessWidget {
  const PromptEntrance({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    if (motion.reduceMotion) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: motion.normal,
      curve: Curves.easeOutBack,
      builder: (context, t, child) => Transform.scale(
        scale: .86 + .14 * t,
        alignment: Alignment.bottomRight,
        child: child,
      ),
      child: child,
    );
  }
}

/// «Skip intro»: a capsule of glass. When the player will skip by itself a
/// lighter place fills it from the start to the end, one second at a time.
class SkipPrompt extends StatefulWidget {
  const SkipPrompt({
    super.key,
    required this.label,
    required this.onSkip,
    this.countdown,
    this.total = 5,
    this.focusNode,
    this.lit = false,
    this.gamepad = false,
    this.okRight = false,
  });

  /// With [lit]: a gamepad is in the hands, so the sign is of its button.
  final bool gamepad;
  final bool okRight;

  /// A TV (DSN-068): «OK» presses it wherever the focus is, so it looks like
  /// the focus and wears the sign of the button.
  final bool lit;

  final String label;
  final VoidCallback onSkip;

  /// Seconds until the player skips by itself; null: it waits.
  final int? countdown;

  /// The seconds the countdown began with.
  final int total;
  final FocusNode? focusNode;

  @override
  State<SkipPrompt> createState() => _SkipPromptState();
}

class _SkipPromptState extends State<SkipPrompt> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    final left = widget.countdown;
    final focused = _focused || widget.lit;
    final ink = focused ? PaTokens.focusLabel : PaTokens.text;
    final filled = left == null || widget.total <= 0
        ? 0.0
        // The second that runs now is on its way.
        : ((widget.total - left + 1) / widget.total).clamp(0.0, 1.0);
    final said = left == null ? widget.label : '${widget.label} ($left)';
    return PromptEntrance(
      child: MinTapTarget(
        child: Semantics(
          button: true,
          focusable: true,
          focused: _focused,
          label: said,
          excludeSemantics: true,
          onTap: widget.onSkip,
          child: FocusableActionDetector(
            focusNode: widget.focusNode,
            mouseCursor: SystemMouseCursors.click,
            onShowHoverHighlight: (v) => setState(() => _hovered = v),
            onFocusChange: (v) => setState(() => _focused = v),
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  widget.onSkip();
                  return null;
                },
              ),
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onSkip,
              child: AnimatedScale(
                scale: focused ? motion.scale(1.05) : 1,
                duration: motion.fast,
                child: PaGlass(
                  level: PaGlassLevel.regular,
                  borderRadius: BorderRadius.circular(99),
                  // Glass without blur, as over a video, does not cut its content.
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: AnimatedContainer(
                            duration: motion.fast,
                            color: focused
                                ? PaTokens.focusRing
                                : PaTokens.text.withValues(
                                    alpha: _hovered ? .1 : 0,
                                  ),
                          ),
                        ),
                        if (left != null)
                          Positioned.fill(
                            child: AnimatedFractionallySizedBox(
                              key: const ValueKey('osd-skip-fill'),
                              duration: motion.reduceMotion
                                  ? Duration.zero
                                  : const Duration(seconds: 1),
                              alignment: AlignmentDirectional.centerStart,
                              widthFactor: filled,
                              child: ColoredBox(
                                color: ink.withValues(alpha: .16),
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            22,
                            13,
                            18,
                            13,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.lit) ...[
                                widget.gamepad
                                    ? PadSign(right: widget.okRight)
                                    : const _OkSign(),
                                const SizedBox(width: 12),
                              ],
                              Flexible(
                                child: Text(
                                  said,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(
                                        color: ink,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: 0,
                                        height: 1.2,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                Icons.skip_next_rounded,
                                color: ink,
                                size: 24,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The button of a remote that presses what wears it.
class _OkSign extends StatelessWidget {
  const _OkSign();

  @override
  Widget build(BuildContext context) => Container(
    width: 30,
    height: 30,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: PaTokens.focusLabel,
    ),
    child: Text(
      'OK',
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        color: PaTokens.focusRing,
        fontSize: 12.5,
        height: 1,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// The lower one of the four buttons under the right thumb. No letter: it is
/// «A» on one gamepad and a cross on another, but always in this place; with
/// [right] the right one.
class PadSign extends StatelessWidget {
  const PadSign({super.key, this.right = false});

  final bool right;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    key: const ValueKey('osd-pad-sign'),
    dimension: 30,
    child: CustomPaint(painter: _PadSignPainter(right: right)),
  );
}

class _PadSignPainter extends CustomPainter {
  const _PadSignPainter({required this.right});

  final bool right;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final way = size.shortestSide * .3;
    final quiet = Paint()
      ..color = PaTokens.focusLabel
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final ok = right ? Offset(way, 0) : Offset(0, way);
    final other = right ? Offset(0, way) : Offset(way, 0);
    for (final at in [Offset(0, -way), Offset(-way, 0), other]) {
      canvas.drawCircle(c + at, size.shortestSide * .13, quiet);
    }
    canvas.drawCircle(
      c + ok,
      size.shortestSide * .19,
      Paint()..color = PaTokens.focusLabel,
    );
  }

  @override
  bool shouldRepaint(_PadSignPainter old) => old.right != right;
}

/// The next episode: its picture, its name, the white capsule whose ring
/// counts down, and the quiet ways out.
class NextPrompt extends StatelessWidget {
  const NextPrompt({
    super.key,
    required this.heading,
    required this.title,
    this.episode,
    required this.play,
    required this.others,
    this.picture,
    this.countdown,
    this.wide = false,
  });

  final String heading;
  final String title;

  /// What of [title] starts, when it is another film or show.
  final String? episode;

  /// «Starts in 9 s»; null while nothing counts.
  final String? countdown;

  /// A frame of the episode, 16:9.
  final Widget? picture;

  /// The picture beside the words, for a low screen.
  final bool wide;
  final Widget play;
  final List<Widget> others;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          children: [
            Text(
              heading,
              style: theme.bodyMedium?.copyWith(
                color: PaTokens.text,
                letterSpacing: 0,
              ),
            ),
            if (countdown case final c?)
              Text(
                c,
                key: const ValueKey('up-next-countdown'),
                style: theme.bodyMedium?.copyWith(
                  color: PaTokens.textSecondary,
                  letterSpacing: 0,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          title,
          key: const ValueKey('up-next-title'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.titleLarge?.copyWith(
            color: PaTokens.text,
            fontWeight: FontWeight.w700,
            letterSpacing: -.3,
            height: 1.2,
          ),
        ),
        if (episode case final e?) ...[
          const SizedBox(height: 4),
          Text(
            e,
            key: const ValueKey('up-next-episode'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.bodyMedium?.copyWith(
              color: PaTokens.textSecondary,
              letterSpacing: 0,
            ),
          ),
        ],
        const SizedBox(height: 14),
        FocusTraversalGroup(
          child: Wrap(
            // The line of the focus does not touch the next button.
            spacing: wide ? 14 : 8,
            runSpacing: wide ? 12 : 8,
            children: [play, ...others],
          ),
        ),
      ],
    );
    const inner = PaTokens.panelRadius - 10;
    // Large words need the room of the picture on a phone.
    final large = MediaQuery.textScalerOf(context).scale(10) > 14;
    final still = picture == null || large && !wide
        ? null
        : ClipRRect(
            borderRadius: BorderRadius.circular(inner),
            child: AspectRatio(aspectRatio: 16 / 9, child: picture),
          );
    return PromptEntrance(
      child: PaGlass(
        level: PaGlassLevel.regular,
        borderRadius: BorderRadius.circular(PaTokens.panelRadius),
        padding: const EdgeInsets.all(10),
        child: SingleChildScrollView(
          child: still == null
              ? Padding(padding: const EdgeInsets.all(8), child: words)
              : wide
              ? Row(
                  children: [
                    SizedBox(width: 176, child: still),
                    const SizedBox(width: 16),
                    Expanded(child: words),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    still,
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
                      child: words,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// A message in the middle of a dark screen: a sign on a disc of dark glass,
/// one large sentence, what to check, one white action.
class PlayerMessage extends StatelessWidget {
  const PlayerMessage({
    super.key,
    required this.icon,
    required this.title,
    required this.hint,
    required this.actions,
    this.below,
  });

  final IconData icon;
  final String title;
  final String hint;
  final List<Widget> actions;
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    // A phone on its side has no height for the sign.
    final low = MediaQuery.sizeOf(context).height < 440;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Semantics(
            liveRegion: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!low) ...[
                  SizedBox.square(
                    dimension: 84,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: PaTokens.text.withValues(alpha: .08),
                      ),
                      child: Icon(icon, size: 36, color: PaTokens.text),
                    ),
                  ),
                  const SizedBox(height: 22),
                ],
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.headlineMedium?.copyWith(
                    color: PaTokens.text,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.5,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  hint,
                  textAlign: TextAlign.center,
                  style: theme.bodyLarge?.copyWith(
                    color: PaTokens.textSecondary,
                    letterSpacing: 0,
                  ),
                ),
                const SizedBox(height: 26),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 16,
                  runSpacing: 14,
                  children: actions,
                ),
                if (below case final b?) ...[const SizedBox(height: 14), b],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
