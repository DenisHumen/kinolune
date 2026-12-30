// SPDX-License-Identifier: MPL-2.0
//
// The page of a show on a TV (DSN-067, docs/design/tv-mode.md 10.4) has three
// places. It opens on the picture of the show and what to press. One «Down»
// brings the seasons and the episodes up as a whole, and the picture is a
// still of the episode in focus. Below them are the shelves of any title,
// without a large picture.
//
// Nothing here is a mode one could get stuck in: what is seen follows from
// how far the page has gone.

import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAnimatedSwap, PaMotion;

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../theme/kinolune_theme.dart' show KColors, KDensity;
import '../../widgets/focusable.dart';
import '../../widgets/format.dart';
import '../../widgets/hero_art.dart';
import '../parts/tv_about.dart';
import '../parts/tv_parts.dart';

/// Room under the captions of the episodes when they stand in their place.
final tvEpisodesFoot = tvPx(57);

/// Of a card in the row of episodes.
final tvEpisodeWidth = tvPx(410);

/// The still, the gap and two lines under it; [text] is the scale of letters.
double tvEpisodeHeight(double text) =>
    tvEpisodeWidth * 9 / 16 + tvPx(20) + tvPx(36 + 4 + 32) * text;

/// «5. The Bridge»; a name that says its number («Episode 5») as it is.
String tvEpisodeName(LibraryItem e) {
  final n = e.episode;
  if (n == null || RegExp('(^|\\D)$n(\\D|\$)').hasMatch(e.title)) {
    return e.title;
  }
  return '$n. ${e.title}';
}

/// How long it is, what is left of it, that it was watched.
String tvEpisodeFacts(AppLocalizations l, ShowEpisode e) {
  final p = e.progress;
  final started = p != null && !e.watched && p.positionMs > 0;
  return [
    if (started) formatRemaining(l, p) else formatRuntime(l, e.item.durationMs),
    if (e.watched) l.formatAllWatched,
  ].where((s) => s.isNotEmpty).join(' · ');
}

/// What the scroll of the page makes of its large pictures. [turn] is where
/// the episodes stand in their place.
@immutable
class TvSeriesLight {
  const TvSeriesLight({
    required this.at,
    required this.turn,
    required this.end,
  });

  final double at, turn, end;

  /// No room to turn: everything is on one screen.
  bool get _flat => turn < 1;

  /// The picture of the show is gone before the still comes: there are never
  /// two sharp pictures at once.
  double get show => _flat ? 1 : (1 - at / turn / .45).clamp(0.0, 1.0);

  double get still {
    if (_flat || at <= 0) return 0;
    if (at <= turn) return ((at / turn - .45) / .55).clamp(0.0, 1.0);
    final way = (end - turn).clamp(1.0, tvPx(240));
    return (1 - (at - turn) / way).clamp(0.0, 1.0);
  }
}

/// The still of the episode in focus from edge to edge, behind the page, and
/// over it whose it is.
class TvEpisodeStage extends StatelessWidget {
  const TvEpisodeStage({
    super.key,
    required this.show,
    required this.episode,
    required this.picture,
    required this.hidden,
    required this.foot,
  });

  final LibraryItem show;

  /// The words are about it at once.
  final ShowEpisode episode;

  /// The one the picture is of: it waits for the remote to stop.
  final ShowEpisode picture;

  /// «Do not reveal»: neither does the large picture.
  final bool Function(ShowEpisode) hidden;

  /// From the bottom of the screen to the top of the seasons.
  final double foot;

  static const _steps = 24;

  /// How dark the room is over the picture at the height [y]: under the words
  /// at the top, and from the seasons ([low]) down. Without a corner in the
  /// curve, or it is seen as a line across the picture.
  static double _shade(double y, double low) {
    double ease(double from, double to) =>
        Curves.easeInOut.transform(((y - from) / (to - from)).clamp(0.0, 1.0));
    return .6 * (1 - ease(0, .32)) + .78 * ease(.28, low) + .22 * ease(low, 1);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final size = MediaQuery.sizeOf(context);
    final margin = KDensity.of(context).pageInsets.left;
    final own = picture.item.backdropUrl;
    final still = (own ?? '').isEmpty ? show.backdropUrl : own;
    final blurred = hidden(picture) && still == own;
    // The seasons are read on a bright still too.
    final dark = (1 - foot / size.height).clamp(.2, .9);
    final facts = [
      tvEpisodeName(episode.item),
      formatRuntime(l, episode.item.durationMs),
      if (episode.progress case final p?
          when !episode.watched && p.positionMs > 0)
        formatRemaining(l, p),
    ].where((s) => s.isNotEmpty).join(' · ');
    Color room(double a) => KColors.bgBase.withValues(alpha: a);
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  for (var i = 0; i <= _steps; i++)
                    room(_shade(i / _steps, dark).clamp(0.0, 1.0)),
                ],
              ),
            ),
            child: PaAnimatedSwap(
              fit: StackFit.expand,
              child: TvBlur(
                key: ValueKey('tv-episode-still-$still'),
                on: blurred,
                child: HeroArt(
                  backdropUrl: still,
                  posterUrl: show.posterUrl,
                  seed: picture.item.id,
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: margin,
          right: margin,
          top: tvPx(60),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                show.title,
                key: const ValueKey('tv-series-title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: tvPx(48),
                  height: 56 / 48,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.2,
                  color: TvColours.text,
                ),
              ),
              SizedBox(height: tvPx(12)),
              Text(
                facts,
                key: const ValueKey('tv-series-episode'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: tvPx(29),
                  height: 36 / 29,
                  color: TvColours.text,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// [TvEpisodeStage] of whatever the remote stands on.
class TvEpisodeStages extends StatefulWidget {
  const TvEpisodeStages({
    super.key,
    required this.show,
    required this.episodes,
    required this.start,
    required this.at,
    required this.hidden,
    required this.foot,
  });

  final LibraryItem show;

  /// Of the season on the screen.
  final List<ShowEpisode> episodes;

  /// The one the row opens on, by its id.
  final String? start;

  /// The one in focus, by its id.
  final ValueListenable<String?> at;
  final bool Function(ShowEpisode) hidden;
  final double foot;

  @override
  State<TvEpisodeStages> createState() => _TvEpisodeStagesState();
}

class _TvEpisodeStagesState extends State<TvEpisodeStages> {
  final _swap = Debouncer(const Duration(milliseconds: 200));
  late String? _picture = widget.at.value;

  @override
  void initState() {
    super.initState();
    widget.at.addListener(_moved);
  }

  void _moved() {
    setState(() {});
    _swap(() {
      if (mounted) setState(() => _picture = widget.at.value);
    });
  }

  @override
  void dispose() {
    widget.at.removeListener(_moved);
    _swap.dispose();
    super.dispose();
  }

  /// Another season has none of the last one's: it begins with its own.
  ShowEpisode _of(String? id) {
    ShowEpisode? find(String? id) =>
        widget.episodes.where((e) => e.item.id == id).firstOrNull;
    return find(id) ?? find(widget.start) ?? widget.episodes.first;
  }

  @override
  Widget build(BuildContext context) => TvEpisodeStage(
    show: widget.show,
    episode: _of(widget.at.value),
    picture: _of(_picture),
    hidden: widget.hidden,
    foot: widget.foot,
  );
}

/// A picture nobody should make out yet.
class TvBlur extends StatelessWidget {
  const TvBlur({super.key, required this.on, required this.child});

  final bool on;
  final Widget child;

  @override
  Widget build(BuildContext context) => on
      ? ClipRect(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
            child: child,
          ),
        )
      : child;
}

/// An episode in the row: the still, its story on the lower part once the
/// focus has stood on it, the number, the name and the time under it.
class TvEpisodeCard extends StatelessWidget {
  const TvEpisodeCard({
    super.key,
    required this.episode,
    required this.still,
    required this.hidden,
    required this.semanticLabel,
    required this.onFocus,
    required this.onTap,
    this.onMenu,
    this.focusNode,
  });

  final ShowEpisode episode;

  /// The picture with its marks; [told]: the story stands where they are.
  final Widget Function(bool told) still;
  final bool hidden;
  final String semanticLabel;
  final ValueChanged<bool> onFocus;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onMenu;
  final FocusNode? focusNode;

  static final _radius = tvPx(16);

  @override
  Widget build(BuildContext context) {
    final about = hidden ? null : episode.item.overview;
    final motion = PaMotion.of(context);
    final started = !episode.watched && (episode.progress?.positionMs ?? 0) > 0;
    return _Focused(
      builder: (context, on, tell, told, tale) => KFocusable(
        focusNode: focusNode,
        onActivate: onTap,
        onContextMenu: onMenu,
        onFocusChange: (f) {
          tell(f);
          onFocus(f);
        },
        radius: _radius,
        focusScale: 1.06,
        light: false,
        shadow: false,
        frame: false,
        clip: false,
        semanticLabel: semanticLabel,
        builder: (context, focused) => TvRim(
          focused: focused,
          radius: _radius,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(_radius),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  still(told),
                  if (about != null && about.isNotEmpty)
                    TvAbout(
                      words: about,
                      shown: focused,
                      from: .26,
                      to: .43,
                      // Over the line of what was watched.
                      foot: started ? tvPx(24) : 0,
                      onUp: tale,
                    ),
                ],
              ),
            ),
          ),
        ),
        below: Padding(
          padding: EdgeInsets.only(top: tvPx(20)),
          child: ExcludeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedDefaultTextStyle(
                  duration: motion.duration(const Duration(milliseconds: 160)),
                  style: DefaultTextStyle.of(context).style.merge(
                    TextStyle(
                      fontSize: tvPx(29),
                      height: 36 / 29,
                      color: on ? TvColours.text : TvColours.textSecond,
                    ),
                  ),
                  child: Text(
                    tvEpisodeName(episode.item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SizedBox(height: tvPx(4)),
                Text(
                  tvEpisodeFacts(context.l10n, episode),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: tvPx(25),
                    height: 32 / 25,
                    color: TvColours.textSecond,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether the focus is on what [builder] made, for the words beside it, and
/// whether its story has come up.
class _Focused extends StatefulWidget {
  const _Focused({required this.builder});

  final Widget Function(
    BuildContext,
    bool on,
    ValueChanged<bool> tell,
    bool told,
    ValueChanged<bool> tale,
  )
  builder;

  @override
  State<_Focused> createState() => _FocusedState();
}

class _FocusedState extends State<_Focused> {
  bool _on = false, _told = false;

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    _on,
    (f) {
      if (mounted && f != _on) setState(() => _on = f);
    },
    _told,
    (t) {
      if (mounted && t != _told) setState(() => _told = t);
    },
  );
}
