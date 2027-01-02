// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCardHover, PaMotion, PaTokens;
import 'package:pa_haptics/pa_haptics.dart';

import '../l10n/l10n.dart';
import '../library/show_airing.dart' show AiringPosterLabel;
import '../integration/library.dart';
import '../review/review_marks.dart';
import '../screens/playback.dart' show playVideo;
import '../screens/quick_look.dart';
import '../shell/film_route.dart';
import '../shell/inline_title.dart';
import '../theme/kinolune_theme.dart';
import '../tv_mode/home/tv_dense.dart';
import '../tv_mode/home/tv_turn.dart';
import '../tv_mode/parts/tv_parts.dart' show TvMatte;
import '../tv_mode/parts/tv_floor.dart' show TvFloorLamp;
import '../tv_mode/parts/tv_shade.dart';
import 'artwork.dart';
import 'poster_art.dart';
import 'card_preview.dart';
import 'empty_art.dart';
import 'focusable.dart';
import 'tv_idle.dart';
import 'watched_art.dart';
import 'watched_dim.dart';
import 'local_pictures.dart' show posterOf;
import 'reach_art.dart';
import 'whole_words.dart';

export 'empty_art.dart' show EmptyArt;

/// 2:3 poster with a caption underneath.
class PosterCard extends StatelessWidget {
  const PosterCard({
    super.key,
    required this.item,
    required this.width,
    this.onTap,
    this.onFocus,
    this.caption,
    this.autofocus = false,
    this.overlay,
    this.onContextMenu,
    this.reviewMark = true,
    this.preview = true,
    this.onPlay,
    this.watched,
    this.title,
    this.titleLines = 1,
    this.onHighlight,
    this.spokenNote,
    this.captioned = true,
  });

  final LibraryItem item;

  /// Off: the words keep their place and are not seen (DSN-066: on a TV only
  /// the poster in focus says its name).
  final bool captioned;

  /// Said by a screen reader after the title (DSN-018: why it is offered).
  final String? spokenNote;

  /// Lines of the title at most (BUG-203: two in the grid of a computer);
  /// the place for them is [cardCaptionHeight]'s.
  final int titleLines;

  /// The pointer is over the poster or the remote's focus on it, or no
  /// longer: the banner of the page shows it (BUG-203).
  final ValueChanged<bool>? onHighlight;

  /// First line under the poster; default: the item's title, which a screen
  /// reader hears in any case.
  final String? title;
  final double width;

  /// Fully watched (UI-068): the poster is muted until focused or hovered
  /// and the screen reader says «просмотрено». Null — a movie or a show
  /// asks [AppServices.watchedTitles].
  final bool? watched;

  /// The glass preview after 3 s in the remote's focus of a TV (redesign
  /// v2, DSN-030); off where the page has a banner and where the card is
  /// not a title. A computer has the quick look on Space instead
  /// (BUG-203): a window beside the pointer covered the search.
  final bool preview;

  /// Space opens the quick look; a season is not a title of its own.
  bool get quickLook =>
      item.kind == ItemKind.movie || item.kind == ItemKind.show;

  /// «Смотреть» in the preview; null plays a movie or an episode from the
  /// start (resume points are offered by the player) and hides the button
  /// for a show.
  final VoidCallback? onPlay;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onFocus;
  final String? caption;
  final bool autofocus;

  /// Drawn over the artwork (badges, UI-008).
  final Widget? overlay;

  /// Long press, right click or the menu key ([KFocusable.onContextMenu]).
  final ValueChanged<Offset>? onContextMenu;

  /// «?» when the review inbox has the item (META-034, UI-037); off where
  /// the [overlay] draws it itself.
  final bool reviewMark;

  @override
  Widget build(BuildContext context) => switch (watched) {
    final w? => _card(context, w),
    null when item.kind == ItemKind.movie || item.kind == ItemKind.show =>
      WatchedTitleBuilder(id: item.id, builder: _card),
    null => _card(context, false),
  };

  Widget _card(BuildContext context, bool watched) => ReachBuilder(
    id: item.id,
    builder: (context, away) => _reached(context, watched, away),
  );

  Widget _reached(BuildContext context, bool watched, bool away) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final review = reviewMark ? ReviewTileMark(itemId: item.id) : null;
    // DSN-053: the page of the title grows out of its picture.
    BuildContext? picture;
    Widget poster() => PosterArt(item: item, subtitle: item.year?.toString());
    final onTap = this.onTap == null
        ? null
        : () {
            FilmOrigin.mark(
              picture,
              item.id,
              radius: d.cardRadius,
              art: (_) => poster(),
            );
            this.onTap!();
          };
    final play =
        onPlay ??
        (item.kind == ItemKind.movie || item.kind == ItemKind.episode
            ? () => playVideo(context, item)
            : null);
    return TvDenseCard(
      child: KHoverCard(
        preview: preview && d.isTv && onTap != null
            ? (context) => KItemPreview(
                item: item,
                subtitle: caption,
                onPlay: play,
                onDetails: onTap,
              )
            : null,
        onHighlight: onHighlight,
        onQuickLook: quickLook && onTap != null
            ? () => unawaited(
                showQuickLook(context, item, onPlay: play, onDetails: onTap),
              )
            : null,
        builder: (onHighlight) => SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              KFocusable(
                haptic: HapticEvent.cardTap,
                autofocus: autofocus,
                onActivate: onTap,
                onFocusChange: onFocus,
                onContextMenu: onContextMenu,
                focusScale: d.isDesktop
                    ? PaTokens.posterHoverScale
                    : d.focusScalePoster,
                lift: true,
                onHighlightChange: onHighlight,
                // UI-068: «просмотрено» not only by colour; an [overlay]
                // with watch marks says it itself.
                semanticLabel: [
                  item.title,
                  if (watched && overlay == null) context.l10n.watchedDone,
                  if (away) context.l10n.outOfReachMark,
                  ?spokenNote,
                ].join(', '),
                builder: (context, active) {
                  final art = TvFloorLamp(
                    focused: active,
                    url: posterOf(context, item),
                    seed: item.id,
                    child: TvShade(
                      focused: active,
                      child: ReachArt(
                        away: away,
                        child: WatchedDim(
                          watched: watched,
                          highlighted: active,
                          child: Builder(
                            builder: (context) {
                              picture = context;
                              return poster();
                            },
                          ),
                        ),
                      ),
                    ),
                  );
                  // UI-057: «Новая серия в чт» / «Сериал завершён».
                  final airing = item.kind == ItemKind.show
                      ? AiringPosterLabel(item: item)
                      : null;
                  return AspectRatio(
                    aspectRatio: 2 / 3,
                    child: overlay == null && review == null && airing == null
                        ? art
                        : Stack(
                            fit: StackFit.expand,
                            children: [art, ?overlay, ?review, ?airing],
                          ),
                  );
                },
              ),
              SizedBox(height: d.isTv ? 10 : 8),
              if (TvDense.of(context) && captioned)
                TvIdleCaption(
                  child: TvDenseCaption(
                    name: title ?? item.title,
                    fact: caption ?? (item.year?.toString() ?? ''),
                  ),
                )
              else
                _Caption(
                  onTap: onTap,
                  onContextMenu: onContextMenu,
                  shown: captioned,
                  children: [
                    Text(
                      title ?? item.title,
                      maxLines: titleLines,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      caption ?? (item.year?.toString() ?? ''),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 16:9 card (Continue watching, episodes) with optional progress.
class LandscapeCard extends StatelessWidget {
  const LandscapeCard({
    super.key,
    required this.seed,
    required this.title,
    required this.width,
    this.imageUrl,
    this.subtitle,
    this.progress,
    this.onTap,
    this.onFocus,
    this.badge,
    this.autofocus = false,
    this.remaining,
    this.art,
    this.onContextMenu,
    this.previewItem,
    this.onDetails,
    this.badgeLeading,
    this.watched = false,
    this.itemId,
  });

  /// The film or episode of the card (UI-085): without colour while its
  /// only server is off. Null — not a title of the library.
  final String? itemId;

  /// Drawn before [badge] (DSN-033: a Twitch VOD's round channel avatar).
  final Widget? badgeLeading;

  /// Fully watched (UI-068): the still is muted until focused or hovered
  /// and the screen reader says «просмотрено».
  final bool watched;

  /// The title of the card for its glass preview after 3 s under the
  /// pointer or the remote's focus (redesign v2, DSN-030); null — no
  /// preview (a channel, a folder). Its «Смотреть» is [onTap] (these
  /// cards play: Continue watching, Up next).
  final LibraryItem? previewItem;

  /// «Подробнее» in the preview; null hides the button.
  final VoidCallback? onDetails;

  final String seed;
  final String title;
  final String? subtitle;
  final String? imageUrl;
  final double width;

  /// Long press, right click, the menu key or a held OK ([KFocusable]).
  final ValueChanged<Offset>? onContextMenu;

  /// Drawn instead of [imageUrl] (UI-032: a frame of the file itself).
  final Widget? art;

  /// Watched share of a started item: a bar along the bottom of the
  /// still. The still stays sharp whole (DSN-033: the UI-037 sharp and
  /// blurred halves read as a broken picture in a row of cards).
  final double? progress;

  /// «ещё N мин» of a started item for the screen reader; the card shows
  /// the time left once, in [subtitle] (DSN-033).
  final String? remaining;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onFocus;
  final String? badge;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => TvDenseCard(
    child: ReachBuilder(id: itemId, builder: _card),
  );

  Widget _card(BuildContext context, bool away) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final item = previewItem;
    return KHoverCard(
      preview: item != null && onTap != null
          ? (context) => KItemPreview(
              item: item,
              subtitle: subtitle,
              progress: progress,
              onPlay: onTap,
              onDetails: onDetails,
            )
          : null,
      builder: (onHighlight) => SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            KFocusable(
              haptic: HapticEvent.cardTap,
              autofocus: autofocus,
              onActivate: onTap,
              onFocusChange: onFocus,
              onContextMenu: onContextMenu,
              lift: true,
              onHighlightChange: onHighlight,
              semanticLabel: [
                title,
                if (watched) context.l10n.watchedDone,
                if (away) context.l10n.outOfReachMark,
              ].join(', '),
              builder: (context, focused) => AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    TvFloorLamp(
                      focused: focused,
                      url: imageUrl,
                      seed: seed,
                      child: TvShade(
                        focused: focused,
                        child: ReachArt(
                          away: away,
                          child: switch (progress) {
                            final p? => ProgressStill(
                              fraction: p,
                              remaining: remaining,
                              child:
                                  art ??
                                  Artwork(
                                    url: imageUrl,
                                    seed: seed,
                                    style: ArtStyle.backdrop,
                                  ),
                            ),
                            null => WatchedDim(
                              watched: watched,
                              highlighted: focused,
                              child:
                                  art ??
                                  Artwork(
                                    url: imageUrl,
                                    seed: seed,
                                    style: ArtStyle.backdrop,
                                  ),
                            ),
                          },
                        ),
                      ),
                    ),
                    if (badge != null)
                      Positioned(
                        left: 8,
                        top: 8,
                        right: 8,
                        child: Row(
                          children: [
                            if (badgeLeading case final b?) ...[
                              b,
                              const SizedBox(width: 6),
                            ],
                            Flexible(
                              // DSN-045: on its own veil, so it reads on a
                              // light still too.
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: KColors.sunken.withValues(alpha: .65),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    badge!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: KColors.onArt,
                                          fontWeight: FontWeight.w700,
                                        ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            SizedBox(height: d.isTv ? 10 : 8),
            if (TvDense.of(context))
              TvIdleCaption(
                child: TvDenseCaption(name: title, fact: subtitle ?? ''),
              )
            else
              _Caption(
                onTap: onTap,
                onContextMenu: onContextMenu,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// The still of a started item in a row (DSN-033): sharp whole, a soft
/// shade at the bottom and the watched share as a bar; the screen reader
/// says «просмотрено 40 %, ещё 23 мин». (UI-037's sharp and blurred halves
/// stay on a show's episode list, where the split reads as progress.)
class ProgressStill extends StatelessWidget {
  const ProgressStill({
    super.key,
    required this.fraction,
    required this.child,
    this.remaining,
  });

  final double fraction;
  final String? remaining;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final f = fraction.clamp(0.0, 1.0);
    return Semantics(
      label: watchedSemantics(
        context.l10n,
        WatchArt.started,
        fraction: f,
        remaining: remaining,
      ),
      child: ExcludeSemantics(
        child: Stack(
          key: const ValueKey('progress-still'),
          fit: StackFit.expand,
          children: [
            child,
            // The bar reads on any still: a shade under it, not a box.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 28,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      KColors.sunken.withValues(alpha: 0),
                      KColors.sunken.withValues(alpha: .45),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 8,
              right: 8,
              bottom: 7,
              child: KProgressBar(value: f, height: 3),
            ),
          ],
        ),
      ),
    );
  }
}

/// A card of redesign v2 (DSN-030) around its [KFocusable]: lifted under
/// the pointer or the remote's focus, a glass [preview] after 3 s, greyed
/// out while another card of the page shows its preview (PaCardHover).
/// [builder] wires the card's highlight into it.
class KHoverCard extends StatefulWidget {
  const KHoverCard({
    super.key,
    required this.builder,
    this.preview,
    this.onHighlight,
    this.onQuickLook,
  });

  /// The card; pass the callback to [KFocusable.onHighlightChange].
  final Widget Function(ValueChanged<bool> onHighlight) builder;

  /// Content of the preview popup; null — no popup.
  final WidgetBuilder? preview;

  /// The card is lifted or no longer.
  final ValueChanged<bool>? onHighlight;

  /// Space on the lifted card of a computer (BUG-203).
  final VoidCallback? onQuickLook;

  @override
  State<KHoverCard> createState() => _KHoverCardState();
}

class _KHoverCardState extends State<KHoverCard> {
  bool _active = false;

  void _onHighlight(bool h) {
    if (h == _active || !mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _onHighlight(h));
      return;
    }
    setState(() => _active = h);
    widget.onHighlight?.call(h);
  }

  @override
  Widget build(BuildContext context) => PaCardHover(
    active: _active,
    previewBuilder: widget.preview,
    child: QuickLookKey(
      active: _active,
      onOpen: widget.onQuickLook,
      child: widget.builder(_onHighlight),
    ),
  );
}

/// 1:1 album tile.
class AlbumCard extends StatelessWidget {
  const AlbumCard({
    super.key,
    required this.seed,
    required this.title,
    required this.subtitle,
    required this.width,
    this.onTap,
    this.artUrl,
    this.art,
    this.onContextMenu,
    this.onHighlight,
    this.mark,
  });

  /// Another picture than the cover at [artUrl]: the covers of a playlist.
  final WidgetBuilder? art;

  /// The card is under the pointer or the remote, or no longer.
  final ValueChanged<bool>? onHighlight;

  /// Over the start of the cover: what kind of card it is (a playlist of a
  /// server).
  final IconData? mark;

  final String seed;
  final String? artUrl;
  final String title;
  final String subtitle;
  final double width;
  final VoidCallback? onTap;

  /// Long press, right click, the menu key or a held OK: the card menu
  /// (an album's, LIB-029), at this global position.
  final ValueChanged<Offset>? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    // DSN-054: the page of the album opens out of its cover.
    BuildContext? picture;
    Widget art() =>
        this.art?.call(context) ??
        Artwork(url: artUrl, seed: seed, style: ArtStyle.album);
    final onTap = this.onTap == null
        ? null
        : () {
            FilmOrigin.mark(
              picture,
              'cover:$seed',
              radius: d.cardRadius,
              art: (_) => art(),
            );
            this.onTap!();
          };
    return TvDenseCard(
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            KFocusable(
              haptic: HapticEvent.cardTap,
              onActivate: onTap,
              onContextMenu: onContextMenu,
              onHighlightChange: onHighlight,
              focusScale: d.focusScalePoster,
              lift: true,
              semanticLabel: title,
              builder: (context, focused) {
                picture = context;
                return AspectRatio(
                  aspectRatio: 1,
                  child: mark == null
                      ? TvFloorLamp(
                          focused: focused,
                          url: artUrl,
                          seed: seed,
                          child: TvShade(focused: focused, child: art()),
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            TvFloorLamp(
                              focused: focused,
                              url: artUrl,
                              seed: seed,
                              child: TvShade(focused: focused, child: art()),
                            ),
                            Positioned(
                              left: 10,
                              top: 10,
                              child: Icon(
                                mark,
                                size: 20,
                                color: KColors.onArt.withValues(alpha: .9),
                              ),
                            ),
                          ],
                        ),
                );
              },
            ),
            SizedBox(height: d.isTv ? 10 : 8),
            if (TvDense.of(context))
              TvIdleCaption(
                child: TvDenseCaption(name: title, fact: subtitle),
              )
            else
              _Caption(
                onTap: onTap,
                onContextMenu: onContextMenu,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class KProgressBar extends StatelessWidget {
  const KProgressBar({super.key, required this.value, this.height = 4});

  final double value;
  final double height;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: KColors.onArt.withValues(alpha: .28)),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: value.clamp(0, 1),
              child: const ColoredBox(color: KColors.onArt),
            ),
          ],
        ),
      ),
    );
  }
}

/// Horizontal row with a header (tvOS shelf).
class MediaRow extends StatelessWidget {
  const MediaRow({
    super.key,
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    required this.height,
    this.onSeeAll,
    this.seeAllTileWidth,
    this.seeAllAspect = 16 / 9,
    this.total,
    this.note,
  });

  /// A line under the heading that may change while the row is looked at
  /// (DSN-018: why these titles). Beside a pointer or a remote its place is
  /// kept while it is empty: nothing jumps.
  final ValueListenable<String?>? note;

  final String title;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double height;
  final VoidCallback? onSeeAll;

  /// On TV, where the header's «Все» is not shown, a focusable «Все» tile of
  /// this width ends the row (QA-015: «Мои видео» has no section in the
  /// menu, so the row is the only way to the whole list).
  final double? seeAllTileWidth;

  /// The shape of that tile: the one of the pictures beside it (DSN-065).
  final double seeAllAspect;

  /// How many there are behind «Все», said on the tile.
  final int? total;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final tile = d.isTv ? seeAllTileWidth : null;
    final seeAll = onSeeAll;
    final count = itemCount + (tile != null && seeAll != null ? 1 : 0);
    final row = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: d.pageInsets.left,
            right: d.pageInsets.right,
            bottom: note != null
                ? 2
                : d.isTv
                ? 6
                : 10,
          ),
          child: Row(
            children: [
              Expanded(
                // Its own node, not a part of the card beside it (BUG-341).
                // As wide as its words: a reader outlines them, not the row.
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  heightFactor: 1,
                  child: Semantics(
                    container: true,
                    header: true,
                    child: Text(
                      title,
                      style: theme.textTheme.titleLarge,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              if (onSeeAll != null && !d.isTv)
                TextButton(
                  onPressed: onSeeAll,
                  child: Text(context.l10n.commonSeeAll),
                ),
            ],
          ),
        ),
        if (note case final note?) _RowNote(note),
        SizedBox(
          height: height,
          child: FocusTraversalGroup(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              padding: EdgeInsets.only(
                left: d.pageInsets.left,
                right: d.pageInsets.right,
                top: d.isTv ? 10 : 4,
              ),
              itemCount: count,
              separatorBuilder: (_, _) => SizedBox(width: d.gap),
              itemBuilder: (context, i) => i < itemCount
                  ? itemBuilder(context, i)
                  : _SeeAllTile(
                      width: tile!,
                      aspect: seeAllAspect,
                      total: total,
                      onTap: seeAll!,
                    ),
            ),
          ),
        ),
      ],
    );
    // DSN-065: Home of a TV turns to it.
    return TvTurns.of(context) ? TvTurn(child: row) : row;
  }
}

/// [MediaRow.note], tucked under the heading.
class _RowNote extends StatelessWidget {
  const _RowNote(this.note);

  final ValueListenable<String?> note;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    // A phone's body text is as large as the heading.
    final text = Theme.of(context).textTheme;
    final style = (d.isPhone ? text.bodySmall : text.bodyMedium)?.copyWith(
      color: KColors.textSecondary,
    );
    return ValueListenableBuilder<String?>(
      valueListenable: note,
      builder: (context, text, _) => text == null && d.isPhone
          ? const SizedBox.shrink()
          : Padding(
              padding: EdgeInsets.only(
                left: d.pageInsets.left,
                right: d.pageInsets.right,
                bottom: 10,
              ),
              child: AnimatedSwitcher(
                duration: PaMotion.of(context).fast,
                // The usual one names the fade by the text, and a note that
                // comes back while it still fades would be there twice.
                transitionBuilder: (child, animation) =>
                    FadeTransition(opacity: animation, child: child),
                layoutBuilder: (current, before) => Stack(
                  alignment: AlignmentDirectional.topStart,
                  children: [...before, ?current],
                ),
                child: Text(
                  text ?? ' ',
                  key: ValueKey(text),
                  maxLines: d.isPhone ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
            ),
    );
  }
}

/// The «Все» tile at the end of a TV row ([MediaRow.seeAllTileWidth]).
class _SeeAllTile extends StatelessWidget {
  const _SeeAllTile({
    required this.width,
    required this.aspect,
    required this.total,
    required this.onTap,
  });

  final double width;
  final double aspect;
  final int? total;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final label = total == null ? l.commonSeeAll : l.tvAllCount(total!);
    return Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        child: KFocusable(
          haptic: HapticEvent.cardTap,
          key: const ValueKey('row-see-all-tile'),
          onActivate: onTap,
          semanticLabel: label,
          light: false,
          builder: (context, focused) => AspectRatio(
            aspectRatio: aspect,
            child: TvMatte(
              focused: focused,
              radius: KDensity.of(context).cardRadius,
              padding: const EdgeInsets.all(10),
              child: Center(
                child: ExcludeSemantics(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(color: TvMatte.ink(focused: focused)),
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

/// Screen title used at the top of root screens.
class PageTitle extends StatelessWidget {
  const PageTitle(
    this.text, {
    super.key,
    this.trailing,
    this.top,
    this.onPicture = false,
  });

  /// A picture may lie under it (Search): the words stand on a soft dark of
  /// their own shape, unseen on the page itself.
  final bool onPicture;

  final String text;
  final Widget? trailing;

  /// Room above; by default that of the first thing on a page.
  final double? top;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final title = Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        top ?? d.safeTop(context),
        d.pageInsets.right,
        d.isTv ? 12 : 16,
      ),
      // The actions move under the title when both do not fit in a line
      // (large text, QA-009).
      child: trailing == null
          ? WholeWords(
              text,
              heading: true,
              style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                shadows: onPicture
                    ? [
                        Shadow(color: KColors.bgBase, blurRadius: 18),
                        Shadow(
                          color: KColors.bgBase.withValues(alpha: .6),
                          blurRadius: 4,
                        ),
                      ]
                    : null,
              ),
            )
          : OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowSpacing: 8,
              children: [
                Text(
                  text,
                  textScaler: headingScaler(context),
                  style: Theme.of(context).textTheme.headlineLarge,
                ),
                trailing!,
              ],
            ),
    );
    return InlineTitleAnchor(title: text, child: title);
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.art,
    this.artHeight = defaultArtHeight,
    this.picture,
  });

  /// Drawn instead of [art], under the same rule.
  final Widget? picture;

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  /// Illustration drawn instead of [icon] (DSN-021) when the screen is
  /// tall enough; [icon] stays for short screens such as a phone in
  /// landscape.
  final EmptyArt? art;

  /// Height of [art]; smaller where the empty state has a fixed height.
  final double artHeight;

  /// Default height of the illustration.
  static const defaultArtHeight = 150.0;

  /// On screens lower than this [icon] is shown instead of [art]. A screen
  /// height, not the space given: empty states sit in
  /// `SliverFillRemaining`, which measures intrinsics (no LayoutBuilder).
  static const minScreenHeightForArt = 480.0;

  @override
  Widget build(BuildContext context) {
    final art = this.art;
    final roomy = MediaQuery.sizeOf(context).height >= minScreenHeightForArt;
    return _body(
      context,
      !roomy
          ? null
          : picture ??
                (art == null ? null : EmptyArtImage(art, height: artHeight)),
    );
  }

  /// A TV (docs/design/tv-mode.md 10.13): one large phrase, one explanation
  /// and what to do. No picture: the moon of an empty library is the only one.
  Widget _tv(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: text.headlineLarge?.copyWith(
                  fontSize: 24,
                  height: 56 / 48,
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              if (message case final m?) ...[
                const SizedBox(height: 10),
                Text(
                  m,
                  style: text.bodyLarge?.copyWith(
                    fontSize: 14.5,
                    height: 40 / 29,
                    color: KColors.textSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (action case final a?) ...[const SizedBox(height: 24), a],
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, Widget? picture) {
    if (KDensity.of(context).isTv) return _tv(context);
    final theme = Theme.of(context);
    // Scrolls when large text (QA-009) makes it taller than its space.
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            picture ?? Icon(icon, size: 56, color: KColors.textTertiary),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action!],
          ],
        ),
      ),
    );
  }
}

/// [child] in the middle of what a page has left, above the glass bar and the
/// mini player of a phone, which float over the end of the page.
class EmptySliver extends StatelessWidget {
  const EmptySliver({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SliverFillRemaining(
    hasScrollBody: false,
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
      child: child,
    ),
  );
}

/// Height of the caption under a card ([titleLines] of the title and one
/// more line), grown with the system text
/// size ([scaler], `MediaQuery.textScalerOf`) so large text (QA-009) makes
/// the rows taller instead of overflowing them.
double cardCaptionHeight(
  KDensity d, [
  TextScaler scaler = TextScaler.noScaling,
  int titleLines = 1,
]) =>
    (d.isTv ? 10 : 8) +
    scaler.scale(d.type.caption) * 1.45 * titleLines +
    scaler.scale(d.type.caption2) * 1.5 +
    6;

/// How much taller two caption lines get with the system text size: added
/// to fixed-height tiles with a title and a subtitle line (QA-009).
double captionGrowth(KDensity d, TextScaler scaler) =>
    cardCaptionHeight(d, scaler) - cardCaptionHeight(d);

/// Grid with columns computed from a minimum item width; each tile is
/// `width * artAspect + extraHeight` tall, so captions never overflow.
class CardGridDelegate extends SliverGridDelegate {
  const CardGridDelegate({
    required this.minItemWidth,
    required this.crossSpacing,
    required this.mainSpacing,
    required this.artAspect,
    required this.extraHeight,
    this.foldGutter,
  });

  final double minItemWidth, crossSpacing, mainSpacing, artAspect, extraHeight;

  /// UI-080: the fold down the middle of the grid ([KDensity.foldGutter]): as
  /// many columns on either side, the gap over it at least this wide.
  final double? foldGutter;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final cross = constraints.crossAxisExtent;
    if (foldGutter case final fold? when cross > fold + 2 * crossSpacing) {
      final gutter = math.max(fold, crossSpacing);
      final half = (cross - gutter) / 2;
      final cols = ((half + crossSpacing) / (minItemWidth + crossSpacing))
          .floor()
          .clamp(1, 99);
      final w = (half - (cols - 1) * crossSpacing) / cols;
      final h = w * artAspect + extraHeight;
      return _FoldedTileLayout(
        columns: cols * 2,
        width: w,
        height: h,
        crossSpacing: crossSpacing,
        mainSpacing: mainSpacing,
        gutter: gutter,
      );
    }
    final cols = ((cross + crossSpacing) / (minItemWidth + crossSpacing))
        .floor()
        .clamp(1, 99);
    final w = (cross - (cols - 1) * crossSpacing) / cols;
    final h = w * artAspect + extraHeight;
    return SliverGridRegularTileLayout(
      crossAxisCount: cols,
      mainAxisStride: h + mainSpacing,
      crossAxisStride: w + crossSpacing,
      childMainAxisExtent: h,
      childCrossAxisExtent: w,
      reverseCrossAxis: false,
    );
  }

  @override
  bool shouldRelayout(CardGridDelegate oldDelegate) =>
      oldDelegate.minItemWidth != minItemWidth ||
      oldDelegate.extraHeight != extraHeight ||
      oldDelegate.artAspect != artAspect ||
      oldDelegate.foldGutter != foldGutter;
}

/// Regular tiles, the right half of the columns moved past the fold.
class _FoldedTileLayout extends SliverGridRegularTileLayout {
  const _FoldedTileLayout({
    required int columns,
    required double width,
    required double height,
    required double crossSpacing,
    required double mainSpacing,
    required double gutter,
  }) : _shift = gutter - crossSpacing,
       super(
         crossAxisCount: columns,
         mainAxisStride: height + mainSpacing,
         crossAxisStride: width + crossSpacing,
         childMainAxisExtent: height,
         childCrossAxisExtent: width,
         reverseCrossAxis: false,
       );

  final double _shift;

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    final tile = super.getGeometryForChildIndex(index);
    if (index % crossAxisCount < crossAxisCount ~/ 2) return tile;
    return SliverGridGeometry(
      scrollOffset: tile.scrollOffset,
      crossAxisOffset: tile.crossAxisOffset + _shift,
      mainAxisExtent: tile.mainAxisExtent,
      crossAxisExtent: tile.crossAxisExtent,
    );
  }
}

/// Caption under a card: clickable with mouse/touch, not a separate focus stop.
class _Caption extends StatelessWidget {
  const _Caption({
    required this.children,
    this.onTap,
    this.onContextMenu,
    this.shown = true,
  });

  final bool shown;

  final List<Widget> children;
  final VoidCallback? onTap;

  /// The menu of the card: without it a long press here would open the card.
  final ValueChanged<Offset>? onContextMenu;

  @override
  Widget build(BuildContext context) => TvIdleCaption(
    child: MouseRegion(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPressStart: onContextMenu == null
            ? null
            : (e) {
                Haptics.play(HapticEvent.longPress);
                onContextMenu!(e.globalPosition);
              },
        onSecondaryTapUp: onContextMenu == null
            ? null
            : (e) => onContextMenu!(e.globalPosition),
        // The card above is the button for screen readers; a second "tap"
        // node with the caption would be a duplicate (UI-021).
        excludeFromSemantics: true,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: shown
              ? PaMotion.of(context).duration(const Duration(milliseconds: 160))
              : Duration.zero,
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The first line is the title the card is already named with:
                // screen readers read it twice (QA-009).
                if (children.isNotEmpty)
                  ExcludeSemantics(child: children.first),
                ...children.skip(1),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
