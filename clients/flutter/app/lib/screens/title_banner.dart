// SPDX-License-Identifier: MPL-2.0
//
// The banner over the lists of titles (BUG-203, as in the Apple TV app):
// the title under the pointer or the focus as a wide picture with its
// name, facts and buttons. About 3 s after it was chosen its trailer plays
// over the picture without sound, once; then the picture stays until
// another title is chosen or the page is left. Home, Movies and TV Shows
// use it.
//
// Which trailer and what may play it are the rules of the title pages
// (UI-036, ADR-0100, ADR-0106): own and server files play behind the text,
// an online video in the official player of its site in a frame of its own
// that nothing covers. Nothing is asked of YouTube or Vimeo for a title the
// user has only passed over.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAnimatedSwap;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../shell/shell_bleed.dart';
import '../theme/kinolune_theme.dart';
import '../trailers/trailer_banner.dart';
import '../trailers/trailer_controller.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/hero_art.dart';
import 'detail_sections.dart' show DetailTitle;
import 'title_facts.dart';

/// How long a title stays chosen before its trailer starts; the controller
/// adds its own short delay.
const bannerTrailerDelay = Duration(milliseconds: 2700);

class TitleBanner extends StatefulWidget {
  const TitleBanner({
    super.key,
    required this.item,
    required this.height,
    required this.top,
    required this.bottom,
    required this.child,
    this.actions = const [],
    this.trailer = false,
    this.onTap,
  });

  final LibraryItem item;

  /// The least height; large text makes the banner taller (QA-009).
  final double height;

  /// Room above the text (the menu of a TV, the status bar) and under it.
  final double top;
  final double bottom;

  /// Name, facts and a few lines of the overview.
  final Widget child;

  /// Buttons under [child].
  final List<Widget> actions;

  /// The user chose this title: its trailer may play.
  final bool trailer;

  /// A click on the picture or the text opens the title, like its poster.
  /// Screen readers and the remote have the poster and [actions].
  final VoidCallback? onTap;

  @override
  State<TitleBanner> createState() => _TitleBannerState();
}

class _TitleBannerState extends State<TitleBanner> {
  TrailerController? _controller;
  Timer? _dwell;
  ScrollPosition? _scroll;
  ValueListenable<TickerModeData>? _ticker;
  bool _covered = false;
  bool _visible = true;

  /// The video has shown its picture once: the frame of an online one and
  /// the sound button stay while it loads on the way.
  bool _framed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scroll = Scrollable.maybeOf(context)?.position;
    if (scroll != _scroll) {
      _scroll?.removeListener(_onScroll);
      _scroll = scroll?..addListener(_onScroll);
    }
    final ticker = TickerMode.getValuesNotifier(context);
    if (ticker != _ticker) {
      _ticker?.removeListener(_onTicker);
      _ticker = ticker..addListener(_onTicker);
      _covered = !ticker.value.enabled;
    }
    _controller?.setReduceMotion(MediaQuery.disableAnimationsOf(context));
    _sync();
  }

  @override
  void didUpdateWidget(TitleBanner old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id || !widget.trailer) _drop();
    _sync();
  }

  @override
  void dispose() {
    _scroll?.removeListener(_onScroll);
    _ticker?.removeListener(_onTicker);
    _drop();
    super.dispose();
  }

  void _onScroll() {
    final s = _scroll;
    if (s == null || !s.hasPixels) return;
    final visible = s.pixels < widget.height * .5;
    if (visible == _visible) return;
    _visible = visible;
    _sync();
  }

  void _onTicker() {
    _covered = !(_ticker?.value.enabled ?? true);
    _sync();
  }

  void _drop() {
    _dwell?.cancel();
    _dwell = null;
    _framed = false;
    _controller?.dispose();
    _controller = null;
  }

  /// Starts to wait for the trailer, or tells the playing one that the
  /// banner is out of sight.
  void _sync() {
    final c = _controller;
    if (c != null) {
      c
        ..setVisible(_visible)
        ..setCovered(_covered);
      return;
    }
    if (!widget.trailer || !_visible || _covered) {
      _dwell?.cancel();
      _dwell = null;
      return;
    }
    _dwell ??= Timer(bannerTrailerDelay, _start);
  }

  void _start() {
    if (!mounted) return;
    final c = TrailerController(item: widget.item, loop: false)
      ..setReduceMotion(MediaQuery.disableAnimationsOf(context));
    c.addListener(() {
      if (!mounted || _controller != c) return;
      setState(() => _framed = _framed || c.frameVisible);
    });
    _controller = c;
    unawaited(c.load(context));
  }

  void _toggleSound(TrailerController c) {
    if (c.muted) Services.read(context).music.pause();
    c.setMuted(!c.muted);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _build(context, constraints.maxWidth),
  );

  Widget _build(BuildContext context, double page) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final item = widget.item;
    // DSN-040: the art runs on under the floating sidebar (or rail).
    final bleed = ShellBleed.startOf(context);

    final c = _controller;
    final mode = c == null || c.ended ? TrailerBannerMode.still : c.mode;
    final video = mode == TrailerBannerMode.fullBleed ? c?.surface : null;

    // An online trailer's frame: beside the text, 16:9, nothing over it.
    // On a TV it goes to the edge of the banner to keep the least size.
    final below = widget.height - widget.top;
    final room = math.max(
      below - widget.bottom,
      math.min(below, trailerFrameMinHeight),
    );
    final frameWidth = (room * 16 / 9).clamp(0.0, page * .46);
    final fits = frameWidth * 9 / 16 >= trailerFrameMinHeight;
    if (c != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_controller == c) c.setFrameFits(fits);
      });
    }
    final framed = mode == TrailerBannerMode.framed && fits;
    final textRoom = framed && _framed
        ? page - d.pageInsets.horizontal - frameWidth - d.gap
        : page - d.pageInsets.horizontal;

    final art = PaAnimatedSwap(
      fit: StackFit.expand,
      // BUG-083, DSN-040: a narrower picture is not stretched; the banner
      // is continued in its colours.
      child: HeroArt(
        key: ValueKey('banner-art-${item.id}'),
        backdropUrl: item.backdropUrl,
        posterUrl: item.posterUrl,
        seed: item.id,
      ),
    );
    Widget picture(Widget? over) => HeroFadeOut(
      from: .42,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // DSN-013: motion.crossfade-art after the debounce, so moving
          // quickly along a row does not start a fade per card; Reduce
          // Motion swaps at once.
          art,
          ?over,
          _BannerScrim(bleed: bleed),
          // DSN-053: the logo and the floating bar stand on the picture.
          if (!d.isPhone) const _TopShade(),
        ],
      ),
    );

    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: widget.height),
      child: Stack(
        alignment: AlignmentDirectional.bottomStart,
        clipBehavior: Clip.none,
        children: [
          // The picture fades out into the page (its background and
          // ambient light) instead of into a flat colour: no seam.
          PositionedDirectional(
            start: -bleed,
            top: 0,
            end: 0,
            bottom: 0,
            // Drawn again by the shell in the strip under the panel: the
            // still picture there while a trailer moves here.
            child: ShellBleedArt(
              under: video == null ? null : picture(null),
              child: picture(
                video == null
                    ? null
                    : ValueListenableBuilder<bool>(
                        valueListenable: video.showing,
                        builder: (context, showing, child) => AnimatedOpacity(
                          key: const ValueKey('title-banner-video'),
                          opacity: showing ? 1 : 0,
                          duration: const Duration(milliseconds: 700),
                          child: child,
                        ),
                        child: video.build(context),
                      ),
              ),
            ),
          ),
          if (widget.onTap case final open?)
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey('title-banner-tap'),
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: open,
                ),
              ),
            ),
          if (c != null && framed)
            PositionedDirectional(
              end: d.pageInsets.right,
              top: widget.top,
              width: frameWidth,
              height: frameWidth * 9 / 16,
              child: IgnorePointer(
                ignoring: !_framed,
                child: Opacity(
                  // Not zero: a web view that is not painted never starts.
                  opacity: _framed ? 1 : .01,
                  child: TrailerFrame(trailer: c),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              widget.top,
              d.pageInsets.right,
              widget.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: (d.isTv ? 520.0 : 600.0).clamp(0, textRoom),
                  ),
                  child: IgnorePointer(child: widget.child),
                ),
                if (widget.actions.isNotEmpty) ...[
                  SizedBox(height: d.isTv ? 14 : 18),
                  // Wraps on a narrow page (long labels in Russian).
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: widget.actions,
                  ),
                ],
              ],
            ),
          ),
          // The sound of the trailer, in the corner and never over the
          // site's own player.
          if (c != null && !framed && video != null && _framed)
            PositionedDirectional(
              end: d.pageInsets.right,
              bottom: widget.bottom,
              child: _SoundButton(
                label: c.muted ? l.homeTrailerSoundOn : l.homeTrailerSoundOff,
                muted: c.muted,
                onPressed: () => _toggleSound(c),
              ),
            )
          else if (c != null && framed && _framed)
            PositionedDirectional(
              end: d.pageInsets.right + frameWidth + 12,
              bottom: widget.bottom,
              child: _SoundButton(
                label: c.muted ? l.homeTrailerSoundOn : l.homeTrailerSoundOff,
                muted: c.muted,
                onPressed: () => _toggleSound(c),
              ),
            ),
        ],
      ),
    );
  }
}

/// The logo of a title on its banner, else its name.
class BannerTitle extends StatelessWidget {
  const BannerTitle({
    super.key,
    required this.item,
    required this.facts,
    this.large = false,
  });

  /// The banner of Home (DSN-053): the largest type of the app.
  final bool large;

  final LibraryItem item;
  final TitleFacts facts;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    return DetailTitle(
      item: item,
      textKey: const ValueKey('title-banner-name'),
      centred: false,
      // The phone's banner is half a screen: a line of text there (UI-072).
      logoUrl: d.isPhone ? null : facts.details?.logoUrl,
      logoHeight: d.isTv ? 64 : 84,
      style: d.isCompact(context)
          ? (large
                ? theme.textTheme.displayLarge
                : theme.textTheme.headlineLarge)
          : large
          ? theme.textTheme.displayLarge?.copyWith(
              fontSize: theme.textTheme.displayLarge!.fontSize! * 1.18,
              letterSpacing:
                  -.022 * theme.textTheme.displayLarge!.fontSize! * 1.18,
            )
          : theme.textTheme.displayMedium,
    );
  }
}

/// The line under the name: year, genres, runtime, age, rating. A phone has
/// the year and the runtime only.
class BannerFacts extends StatelessWidget {
  const BannerFacts({super.key, required this.item, required this.facts});

  final LibraryItem item;
  final TitleFacts facts;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final show = item.kind == ItemKind.show;
    final phone = KDensity.of(context).isPhone;
    return Text(
      phone
          ? [
              if (item.year case final y?) '$y',
              if (show) l.homeKindShow else formatRuntime(l, item.durationMs),
            ].where((s) => s.isNotEmpty).join('  ·  ')
          : titleFactsLine(
              l,
              item,
              facts,
              lead: show
                  ? [
                      if (item.year case final y?) '$y',
                      l.homeKindShow,
                    ].join('  ·  ')
                  : null,
            ),
      maxLines: phone ? null : 1,
      overflow: phone ? null : TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelMedium,
    );
  }
}

/// The round sound button of the banner.
class _SoundButton extends StatelessWidget {
  const _SoundButton({
    required this.label,
    required this.muted,
    required this.onPressed,
  });

  final String label;
  final bool muted;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: KFocusable(
        key: const ValueKey('title-banner-sound'),
        onActivate: onPressed,
        focusScale: d.focusScaleButton,
        radius: 999,
        light: false,
        semanticLabel: label,
        builder: (context, focused) => Container(
          width: d.isPhone ? 48 : 42,
          height: d.isPhone ? 48 : 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: focused
                ? KColors.focusFill
                : KColors.bgBase.withValues(alpha: .6),
          ),
          child: Icon(
            muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            size: 20,
            color: focused ? KColors.focusLabel : KColors.textPrimary,
          ),
        ),
      ),
    );
  }
}

/// The top of a picture under the navigation, eased out without a line.
class _TopShade extends StatelessWidget {
  const _TopShade();

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: SizedBox(
      height: 150,
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              for (final a in const [.58, .5, .32, .13, .03, 0.0])
                KColors.bgBase.withValues(alpha: a),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The text side of the banner darkens into the page colour; on a phone the
/// text sits under the picture's lower part. Under the sidebar the art
/// stays a little lighter, for the glass to pick up its colours.
class _BannerScrim extends StatelessWidget {
  const _BannerScrim({required this.bleed});
  final double bleed;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) => DecoratedBox(
      decoration: BoxDecoration(
        gradient: KDensity.of(context).isPhone
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  KColors.bgBase.withValues(alpha: .3),
                  KColors.bgBase.withValues(alpha: 0),
                  KColors.bgBase.withValues(alpha: .08),
                  // UI-072: the text block starts below the middle; it
                  // reads on a light still.
                  KColors.bgBase.withValues(alpha: .7),
                  KColors.bgBase.withValues(alpha: .86),
                ],
                stops: const [0, .2, .42, .66, .86],
              )
            : LinearGradient(
                begin: AlignmentDirectional.centerStart,
                end: AlignmentDirectional.centerEnd,
                colors: [
                  KColors.bgBase.withValues(alpha: .72),
                  KColors.bgBase.withValues(alpha: .66),
                  KColors.bgBase.withValues(alpha: .46),
                  KColors.bgBase.withValues(alpha: .22),
                  KColors.bgBase.withValues(alpha: .06),
                  KColors.bgBase.withValues(alpha: 0),
                ],
                stops: _textScrimStops(c.maxWidth, bleed),
              ),
      ),
    ),
  );
}

/// Stops of the text scrim over [total] px whose first [bleed] px run under
/// the sidebar: dark from the page's start edge, clear at 80 % of the page.
List<double> _textScrimStops(double total, double bleed) {
  if (!total.isFinite || total <= 0) return const [0, .14, .3, .46, .6, .74];
  final page = (total - bleed).clamp(1.0, double.infinity);
  double at(double share) => (bleed + page * share) / total;
  return [0, at(.14), at(.3), at(.46), at(.6), at(.74)];
}
