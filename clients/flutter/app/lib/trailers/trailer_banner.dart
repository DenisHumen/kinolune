// SPDX-License-Identifier: MPL-2.0
//
// Pieces of the trailer banner (UI-036) used by the detail hero: the
// slowly moving backdrop, the frame of an online trailer, the «Трейлер»
// button and «вверх» on the TV remote.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../achievements/foreign_player.dart';
import '../integration/player.dart' show ownLanguageName;
import '../l10n/l10n.dart';
import '../screens/detail_actions.dart';
import '../screens/twitch/twitch_embed_desktop.dart' show EmbedWaiting;
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/focusable.dart';
import '../widgets/local_pictures.dart';
import 'trailer_controller.dart';

/// Key of the «Трейлер» button (tests).
const trailerButtonKey = ValueKey('detail-trailer');

/// The smallest frame an online trailer plays in, logical pixels high:
/// YouTube's rules want a player of at least 200 × 200.
const trailerFrameMinHeight = 200.0;

/// A backdrop that drifts and zooms very slowly once [moving] (the «живой» фон
/// of a page without a playable trailer): away and back where it was, then it
/// rests. A page left open would draw the whole night otherwise (DSN-074).
class LiveBackdrop extends StatefulWidget {
  const LiveBackdrop({super.key, required this.moving, required this.child});

  final bool moving;
  final Widget child;

  @override
  State<LiveBackdrop> createState() => _LiveBackdropState();
}

class _LiveBackdropState extends State<LiveBackdrop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 24),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(LiveBackdrop old) {
    super.didUpdateWidget(old);
    if (old.moving != widget.moving) _sync();
  }

  void _sync() {
    if (widget.moving) {
      unawaited(_c.repeat(reverse: true, count: 2));
    } else {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final t = Curves.easeInOut.transform(_c.value);
        return Transform.scale(
          key: const ValueKey('trailer-live-backdrop'),
          scale: 1 + .08 * t,
          alignment: Alignment(.6 - 1.2 * t, -.2),
          child: child,
        );
      },
    ),
  );
}

/// The «Трейлер» button of a page; hidden while there is none.
Widget? trailerButton(BuildContext context, TrailerController? trailer) {
  if (trailer?.trailer == null) return null;
  // DSN-067: one of the circles of a TV, the main action stands alone.
  if (KDensity.of(context).isTv) {
    return DetailRoundButton(
      key: trailerButtonKey,
      icon: Icons.movie_outlined,
      label: context.l10n.detailTrailer,
      onPressed: () => unawaited(trailer!.openFullScreen(context)),
    );
  }
  return KButton(
    key: trailerButtonKey,
    icon: Icons.movie_outlined,
    label: context.l10n.detailTrailer,
    onPressed: () => unawaited(trailer!.openFullScreen(context)),
  );
}

/// Key of «Язык трейлера» in the «•••» menu (tests).
const trailerLanguageKey = ValueKey('detail-trailer-language');

/// «Язык трейлера» of the «•••» menu (DSN-019): the languages this title has
/// a trailer in, the one that plays now ticked. Null with nothing to choose:
/// a trailer of its own, one language, internet trailers off.
DetailMenuEntry? trailerLanguageEntry(
  BuildContext context,
  TrailerController trailer, {
  required Rect? Function() anchor,
}) {
  final now = trailer.trailer?.language;
  if (trailer.languages.isEmpty || !(trailer.trailer?.source.online ?? false)) {
    return null;
  }
  final l = context.l10n;
  return DetailMenuEntry(
    key: trailerLanguageKey,
    icon: Icons.translate_rounded,
    label: l.detailTrailerLanguage,
    note: now == null ? null : ownLanguageName(now),
    onPick: () => showDetailMenu(
      context,
      label: l.detailTrailerLanguage,
      anchor: anchor(),
      sections: [
        DetailMenuSection(title: l.detailTrailerLanguage, [
          for (final code in trailer.languages)
            DetailMenuEntry(
              key: ValueKey('trailer-language-$code'),
              icon: code == now ? Icons.check_rounded : null,
              selected: code == now,
              label: ownLanguageName(code),
              onPick: () => trailer.chooseLanguage(code),
            ),
        ]),
      ],
    ),
  );
}

/// «Вверх» on the TV remote from the top row of the page's buttons opens
/// the trailer full screen. Arrow up from a lower row of buttons still
/// moves to the row above.
class TrailerUpKey extends StatelessWidget {
  const TrailerUpKey({
    super.key,
    required this.trailer,
    required this.enabled,
    required this.child,
  });

  final TrailerController? trailer;

  /// Only on TVs.
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (node, event) {
      final t = trailer;
      if (!enabled ||
          t?.trailer == null ||
          event is! KeyDownEvent ||
          event.logicalKey != LogicalKeyboardKey.arrowUp) {
        return KeyEventResult.ignored;
      }
      final focused = FocusManager.instance.primaryFocus;
      if (focused == null) return KeyEventResult.ignored;
      final top = focused.rect.top;
      final above = node.traversalDescendants.any(
        (n) => n != focused && n.rect.bottom <= top + 1,
      );
      if (above) return KeyEventResult.ignored;
      unawaited(t!.openFullScreen(context));
      return KeyEventResult.handled;
    },
    child: child,
  );
}

/// The frame of an online trailer in the banner. It stands on the page from
/// the start with the title's picture; the official player fades in over it
/// once the video plays and out when it stops. Nothing is drawn over the
/// player.
class TrailerFrame extends StatelessWidget {
  const TrailerFrame({super.key, required this.trailer});

  final TrailerController trailer;

  @override
  Widget build(BuildContext context) {
    final s = trailer.surface;
    final shown = trailer.frameVisible;
    final item = trailer.item;
    final radius = BorderRadius.circular(KDensity.of(context).cardRadius);
    return DecoratedBox(
      key: const ValueKey('trailer-frame'),
      decoration: BoxDecoration(
        color: KColors.bgBase,
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: KColors.sunken.withValues(alpha: .5),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Screen readers and the remote use the «Трейлер» button.
            ExcludeSemantics(
              child: GestureDetector(
                key: const ValueKey('trailer-frame-poster'),
                onTap: () => unawaited(trailer.openFullScreen(context)),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Artwork(
                      url: item.backdropUrl ?? posterOf(context, item),
                      seed: item.id,
                      style: ArtStyle.backdrop,
                      wholeScreen: true,
                    ),
                    ColoredBox(color: KColors.sunken.withValues(alpha: .35)),
                    const Center(
                      child: Icon(
                        Icons.play_arrow_rounded,
                        color: KColors.onArt,
                        size: 56,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (s != null)
              IgnorePointer(
                ignoring: !shown,
                child: ExcludeSemantics(
                  excluding: !shown,
                  child: AnimatedOpacity(
                    key: const ValueKey('trailer-frame-fade'),
                    // Not zero: a web view that is not painted is taken out
                    // of the window and never starts.
                    opacity: shown ? 1 : .01,
                    duration: PaMotion.of(context).slow,
                    child: ForeignPlayerScope(
                      active: shown,
                      child: EmbedWaiting(
                        waiting: !shown,
                        child: s.build(context),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
