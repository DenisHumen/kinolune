// SPDX-License-Identifier: MPL-2.0
//
// Parts of the movie and show Detail screens (UI-009, UI-010, 01 §2.2):
// the backdrop and the title of the hero, technical badges,
// external ratings, cast and crew, extras, the collection row and the
// technical information of the file. Badges are plain text chips with a
// white outline (01 §4.5 badge/*): no Dolby or DTS logos.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaAnimatedSize, PaCardRow, PaGlass, PaGlassLevel, PaWaiting;

import '../cast/cast_plan.dart' show containerOf;
import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../shell/film_route.dart' show FilmWords;
import '../shell/glass_nav_bar.dart' show BarBack, PageTopShade, WantsBarBack;
import '../shell/shell_bleed.dart';
import '../theme/kinolune_theme.dart';
import '../trailers/trailer_banner.dart';
import '../trailers/trailer_controller.dart';
import '../trailers/trailer_platform.dart' show TrailerSurface;
import '../tv_mode/parts/tv_parts.dart' show tvPx;
import '../tv_mode/parts/tv_light.dart' show TvTamed;
import '../tv_mode/title/tv_raise.dart';
import '../widgets/artwork.dart';
import '../widgets/poster_art.dart';
import '../widgets/artwork_image.dart';
import '../widgets/cards.dart';
import '../widgets/art_room.dart';
import '../widgets/focusable.dart';
import '../widgets/hero_scrim.dart';
import '../widgets/format.dart';
import '../widgets/hero_art.dart';
import '../widgets/local_pictures.dart';
import 'video_opening.dart';
import 'ways_row.dart';
import '../widgets/k_panel.dart';
import '../widgets/waiting.dart';
import 'season_art.dart';

// ------------------------------------------------------------------ badges

/// Resolution class of a frame: `4K`, `1080p`, `720p`, `SD`.
String? resolutionLabel(int? width, int? height) {
  final w = width ?? 0, h = height ?? 0;
  if (w <= 0 && h <= 0) return null;
  if (w >= 3200 || h >= 2000) return '4K'; // l10n-ignore
  if (w >= 1800 || h >= 1000) return '1080p'; // l10n-ignore
  if (w >= 1200 || h >= 700) return '720p'; // l10n-ignore
  return 'SD'; // l10n-ignore
}

String hdrLabel(HdrFormat f) => switch (f) {
  HdrFormat.dolbyVision => 'Dolby Vision', // l10n-ignore
  HdrFormat.hdr10Plus => 'HDR10+', // l10n-ignore
  HdrFormat.hdr10 => 'HDR10', // l10n-ignore
  HdrFormat.hlg => 'HLG', // l10n-ignore
};

/// Text of an audio format slug of pa-probe, null for formats not worth a
/// badge (AAC, MP3…).
String? audioLabel(String slug) => switch (slug) {
  'atmos' => 'Atmos', // l10n-ignore
  'dts_x' => 'DTS:X', // l10n-ignore
  'truehd' => 'TrueHD', // l10n-ignore
  'dts_hd_ma' => 'DTS-HD MA', // l10n-ignore
  'dts_hd_hra' => 'DTS-HD', // l10n-ignore
  'dts' => 'DTS', // l10n-ignore
  'eac3' => 'DD+', // l10n-ignore
  'ac3' => 'DD', // l10n-ignore
  'flac' => 'FLAC', // l10n-ignore
  'pcm' => 'PCM', // l10n-ignore
  _ => null,
};

/// Badges of the file an item plays: resolution, the strongest HDR format
/// and the best audio (object audio first). Without probe data, what the
/// release name of the default version says.
List<String> techBadges(TechInfo? tech, MediaVersion? version) {
  final out = <String>[];
  final res = resolutionLabel(tech?.width, tech?.height) ?? version?.resolution;
  if (res != null && res.isNotEmpty) out.add(res);
  final hdr = tech?.hdr ?? const <HdrFormat>[];
  if (hdr.isNotEmpty) {
    out.add(hdrLabel(hdr.first));
  } else if (version?.hdr case final h? when h.isNotEmpty) {
    out.add(h.toUpperCase() == 'DV' ? hdrLabel(HdrFormat.dolbyVision) : h);
  }
  final audio = tech?.audioFormats ?? const <String>[];
  final object = audio.where((a) => a == 'atmos' || a == 'dts_x');
  final codec = audio
      .map(audioLabel)
      .nonNulls
      .where(
        (a) => a != 'Atmos' && a != 'DTS:X', // l10n-ignore
      );
  if (object.isNotEmpty) out.add(audioLabel(object.first)!);
  if (codec.isNotEmpty) out.add(codec.first);
  return out;
}

/// A monochrome text badge (4K, HDR10, Atmos): a quiet filled capsule
/// in bold (DSN-030; no outline since DSN-051: it is not a button), no logos.
class TechBadge extends StatelessWidget {
  const TechBadge(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => FactChip(text, outlined: true);
}

/// One fact of a Detail page (year, runtime, genres, a rating, a quality
/// badge) as a quiet capsule over the artwork (DSN-030). [outlined] chips
/// are the technical badges. Every chip sits on a dark veil (a frosted
/// look without the cost of a blur per chip), so its text keeps its
/// contrast over light posters (DSN-028 §8).
class FactChip extends StatelessWidget {
  /// Opacity of the dark veil: white text keeps ≥ 4.5:1 even over white.
  static const _veil = .65;

  const FactChip(this.text, {super.key, this.icon, this.outlined = false});
  final String text;
  final IconData? icon;
  final bool outlined;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final style = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: KColors.onArt,
      fontSize: d.type.caption + (outlined ? 0 : 1),
      fontWeight: outlined ? FontWeight.w700 : FontWeight.w500,
      letterSpacing: outlined ? .4 : null,
      height: 1.2,
    );
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: d.isTv ? 12 : 10,
        vertical: d.isTv ? 5 : 4,
      ),
      decoration: BoxDecoration(
        // A dark veil of `bg.sunken` under every chip keeps the white
        // text readable (≥ 4.5:1) over the lightest artwork: the scrim of
        // the hero fades out towards the right, the chips do not.
        color: KColors.sunken.withValues(alpha: _veil),
        borderRadius: BorderRadius.circular(999),
        // DSN-051: no outline — a capsule with a frame reads as a button
        // (layout.md, progressive disclosure).
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            // DSN-051: the accent means «act» or «selected»; a rating
            // star takes the colour of its text (color.md).
            Icon(icon, size: d.type.caption + 3, color: KColors.onArt),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}

/// The facts of a Detail page as one wrap of chips (DSN-030): [facts]
/// (year, runtime or what is left, genres) first, then the technical
/// [badges] and the external [ratings]. The wrap carries [factsKey], so a
/// test reads the facts as the texts of its chips.
class DetailFacts extends StatelessWidget {
  const DetailFacts({
    super.key,
    required this.factsKey,
    this.facts = const [],
    this.badges = const [],
    this.ratings = const [],
    this.waits = false,
  });

  /// Quality and ratings are being read: on a phone, where they are a line of
  /// their own, its place is kept.
  final bool waits;

  final Key factsKey;
  final List<String> facts;
  final List<String> badges;
  final List<ExternalRating> ratings;

  @override
  Widget build(BuildContext context) {
    final compact = KDensity.of(context).isCompact(context);
    if (facts.isEmpty &&
        badges.isEmpty &&
        ratings.isEmpty &&
        !(waits && compact)) {
      return const SizedBox.shrink();
    }
    // UI-072: on a phone the facts are one line of text (two at most)
    // instead of up to four rows of chips; quality and ratings stay chips.
    if (compact) {
      return Column(
        key: factsKey,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (facts.isNotEmpty)
            _FactsLine([
              // A fact breaks only where it must: «17 ч 50 мин» stays whole.
              for (final f in facts) _whole(context, f),
            ]),
          if (badges.isNotEmpty || ratings.isNotEmpty) ...[
            if (facts.isNotEmpty) const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final b in badges) TechBadge(b),
                ...ratingChips(context, ratings),
              ],
            ),
          ] else if (waits) ...[
            if (facts.isNotEmpty) const SizedBox(height: 8),
            PaWaiting(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  for (var i = 0; i < 3; i++)
                    const Stack(
                      children: [
                        WaitingRoom(
                          child: TechBadge('1080p'), // l10n-ignore
                        ),
                        Positioned.fill(child: WaitingShape(radius: 6)),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ],
      );
    }
    // DSN-051: on larger screens too the facts are a line of text, and
    // only quality and ratings are capsules: seven framed chips read as
    // buttons and wrapped onto a second row on the TV.
    final d = KDensity.of(context);
    // DSN-067: on a TV everything is one line of words, no capsules beside
    // those one can press.
    if (d.isTv) {
      final number = NumberFormat(
        '0.0',
        Localizations.localeOf(context).toLanguageTag(),
      );
      return KeyedSubtree(
        key: factsKey,
        child: Text(
          [
            for (final f in facts) f.contains(',') ? f : _whole(context, f),
            // «DTS-HD» does not break at its hyphen.
            for (final b in badges)
              _whole(context, b).replaceAll('-', '\u2011'),
            for (final r in ratings)
              '★\u00a0${ratingSourceLabel(r.source)}\u00a0'
                  '${number.format(r.value)}',
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            fontSize: d.type.caption + 2,
            height: 1.35,
            fontWeight: FontWeight.w500,
            color: KColors.onArt,
          ),
        ),
      );
    }
    return Wrap(
      key: factsKey,
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (facts.isNotEmpty)
          Text(
            // A length stays whole («17 h 50 min»); a list of genres may
            // break after its commas.
            [for (final f in facts) f.contains(',') ? f : _whole(context, f)]
                .join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              fontSize: d.type.caption + 2,
              fontWeight: FontWeight.w500,
              color: KColors.onArt,
              // Over the artwork beside the title, as the title itself.
              shadows: [
                Shadow(
                  color: KColors.sunken.withValues(alpha: .6),
                  blurRadius: 8,
                ),
              ],
            ),
          ),
        // Together: where the line is too short they all go to the next one,
        // not the last of them alone.
        if (badges.isNotEmpty || ratings.isNotEmpty)
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final b in badges) TechBadge(b),
              ...ratingChips(context, ratings),
            ],
          ),
      ],
    );
  }
}

/// The facts of a phone, «2010 · 1 h 56 min · Drama», in the middle. A line
/// that has to break does so between two facts, and the dot between them goes
/// with it (BUG-456).
class _FactsLine extends StatelessWidget {
  const _FactsLine(this.facts);
  final List<String> facts;

  @override
  Widget build(BuildContext context) {
    final caption = KDensity.of(context).type.caption + 1;
    final style = Theme.of(context).textTheme.labelMedium?.copyWith(
      fontSize: caption,
      // Whole pixels: 20 a line at the usual size.
      height: 20 / caption,
      color: KColors.textPrimary,
    );
    return LayoutBuilder(
      builder: (context, box) {
        const dot = ' · ';
        final line = facts.join(dot);
        final painter = TextPainter(
          text: TextSpan(
            text: line,
            style: DefaultTextStyle.of(context).style.merge(style),
          ),
          textAlign: TextAlign.center,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
        )..layout(maxWidth: box.maxWidth);
        int lineOf(int at) =>
            painter.getLineBoundary(TextPosition(offset: at)).start;
        final text = StringBuffer(facts.first);
        var end = facts.first.length;
        for (final fact in facts.skip(1)) {
          final start = end + dot.length;
          text
            ..write(lineOf(end - 1) == lineOf(start) ? dot : '\n')
            ..write(fact);
          end = start + fact.length;
        }
        painter.dispose();
        return Text(
          '$text',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: style,
        );
      },
    );
  }
}

/// [fact] on one line; at large text it may be wider than the page, and then
/// it breaks between its words, not inside one.
String _whole(BuildContext context, String fact) =>
    MediaQuery.textScalerOf(context).scale(10) >= 15
    ? fact
    : fact.replaceAll(' ', '\u00a0');

// ----------------------------------------------------------------- ratings

/// The service of a rating as people write it (`TMDB`, `IMDb`…).
String ratingSourceLabel(String source) => switch (source) {
  'tmdb' => 'TMDB', // l10n-ignore
  'imdb' => 'IMDb', // l10n-ignore
  'shikimori' => 'Shikimori', // l10n-ignore
  'anilist' => 'AniList', // l10n-ignore
  'kitsu' => 'Kitsu', // l10n-ignore
  _ => source.toUpperCase(),
};

/// `★ TMDB 7.8` chips, one per rating.
List<Widget> ratingChips(BuildContext context, List<ExternalRating> ratings) {
  if (ratings.isEmpty) return const [];
  final l = context.l10n;
  final locale = Localizations.localeOf(context).toLanguageTag();
  final f = NumberFormat('0.0', locale);
  return [
    for (final (i, r) in ratings.indexed)
      Semantics(
        // The first chip is the ratings' anchor for tests.
        key: i == 0 ? const ValueKey('detail-ratings') : null,
        label: r.votes == null ? null : l.detailRatingVotes(r.votes!),
        child: FactChip(
          '${ratingSourceLabel(r.source)} ${f.format(r.value)}',
          icon: Icons.star_rounded,
        ),
      ),
  ];
}

// ------------------------------------------------------------------- hero

/// The hero of a Detail page: the backdrop with the back button (not on
/// TV) and [child] at its bottom left, at least most of the screen high.
class DetailHero extends StatefulWidget {
  const DetailHero({
    super.key,
    required this.item,
    required this.child,
    this.trailer,
    this.poster = true,
    this.art,
    this.strip = false,
  });

  final LibraryItem item;

  /// The art of the selected season (UI-066); null: the item's own. A
  /// trailer on the banner always plays over the item's own backdrop.
  final DetailArt? art;

  /// The poster beside [child] on tablets and desktops (DSN-030), where the
  /// page has no wide picture.
  final bool poster;

  /// A row of episodes follows (DSN-054): the words stand higher, over the
  /// middle of the picture, and the row lies on its lower part, so the
  /// episodes are on the first screen. The page paints its slivers in order
  /// ([SliverPaintOrder.lastIsTop]): the picture reaches under them.
  final bool strip;

  /// Title, metadata and actions at the bottom left of the backdrop.
  final Widget child;

  /// The page's trailer (UI-036): the banner plays it behind the scrims
  /// (own and server files) or in a frame above the title (online videos).
  final TrailerController? trailer;

  @override
  State<DetailHero> createState() => _DetailHeroState();
}

class _DetailHeroState extends State<DetailHero> {
  final _stack = GlobalKey();
  final _info = GlobalKey();

  /// Top of the title column inside the hero, measured after layout.
  double? _infoTop;

  /// Width of the page itself: the window without the sidebar (BUG-138).
  double? _pageWidth;
  ScrollPosition? _scroll;
  ValueListenable<TickerModeData>? _ticker;
  double _heroHeight = 0;

  TrailerController? get _trailer => widget.trailer;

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
      _onTicker();
    }
    _trailer?.setReduceMotion(MediaQuery.disableAnimationsOf(context));
  }

  void _onScroll() {
    final s = _scroll;
    if (s == null || !s.hasPixels || _heroHeight <= 0) return;
    _trailer?.setVisible(s.pixels < _heroHeight * .5);
  }

  void _onTicker() => _trailer?.setCovered(!(_ticker?.value.enabled ?? true));

  /// TV: the banner pauses when the focus leaves the top part; when it
  /// comes back the page scrolls up so the banner shows whole again.
  ///
  /// DSN-053: with the keys of a computer too the page goes back to its top
  /// with the focus: the picture and «Назад» are above the buttons.
  void _onFocus(bool has, bool tv) {
    final trailer = _trailer;
    if (tv) {
      trailer?.setFocusAway(!has);
    } else if (!KFocusLook.shownIn(context)) {
      return;
    }
    final s = _scroll;
    if (has && s != null && s.hasPixels && s.pixels > 0) {
      if (MediaQuery.disableAnimationsOf(context)) return s.jumpTo(0);
      unawaited(
        s.animateTo(
          0,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_onScroll);
    _ticker?.removeListener(_onTicker);
    super.dispose();
  }

  void _measure() {
    if (!mounted) return;
    final stack = _stack.currentContext?.findRenderObject();
    final info = _info.currentContext?.findRenderObject();
    if (stack is! RenderBox || info is! RenderBox || !info.hasSize) return;
    final top = info.localToGlobal(Offset.zero, ancestor: stack).dy;
    final width = stack.size.width;
    if (_infoTop == null ||
        (top - _infoTop!).abs() > 1 ||
        _pageWidth != width) {
      setState(() {
        _infoTop = top;
        _pageWidth = width;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final screen = MediaQuery.sizeOf(context);
    // Whole pixels: the fade at the end left a thin line of the picture on
    // a part of one.
    final heroHeight =
        (screen.height *
                (d.isCompact(context)
                    ? .64
                    : (d.isPhone ? .7 : (d.isTv ? .9 : .84))))
            .floorToDouble();
    _heroHeight = heroHeight;
    final wordsHeight = widget.strip && d.isTv
        // The seasons and the tops of the episodes are in sight below; one
        // «Down» brings them up (DSN-067).
        ? screen.height - tvPx(250)
        : widget.strip
        ? (screen.height * (d.isCompact(context) ? .5 : (d.isPhone ? .56 : .6)))
              .floorToDouble()
        : heroHeight;
    // BUG-095: below the notch and the status bar (the back button sits in
    // a SafeArea), plus room for that button: a tall title column on a
    // narrow phone grows upward and must stop under it.
    // DSN-046: on a phone the picture is seen first, the title stands under
    // it (in landscape there is no height to give away).
    final topPad = math.max(
      // With the floating bar «Назад» stands in its row (DSN-053): that room
      // goes to the words, and to an online trailer over them.
      d.safeTop(context) +
          (d.isTv || BarBack.maybeOf(context) != null ? 0 : 56),
      d.isCompact(context) && screen.height > screen.width
          ? screen.height * (widget.strip ? .28 : .36)
          : 0.0,
    );
    final trailer = _trailer;
    if (trailer != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    }

    // An online trailer's frame: above the title, right-aligned (full
    // width on phones), 16:9, never covered by anything.
    Rect? frame;
    if (trailer != null && _infoTop != null) {
      final top = topPad;
      final page = _pageWidth ?? screen.width;
      final room = _infoTop! - top - 16;
      final maxW = d.isPhone
          ? page - d.pageInsets.left - d.pageInsets.right
          : page * .5;
      final above = room <= 0 ? 0.0 : (room * 16 / 9).clamp(0.0, maxW);
      // DSN-054: the words of a show stand higher; there the frame goes
      // beside them, over the row of episodes.
      final beside = d.isPhone
          ? 0.0
          : math.max(
              0.0,
              math.min(
                page - d.pageInsets.horizontal - detailColumnWidth(d) - 24,
                (wordsHeight - top - 16) * 16 / 9,
              ),
            );
      final w = math.max(above, beside);
      final h = w * 9 / 16;
      final fits = h >= trailerFrameMinHeight;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => trailer.setFrameFits(fits),
      );
      if (fits) {
        frame = Rect.fromLTWH(page - d.pageInsets.right - w, top, w, h);
      }
    }

    final hero = Stack(
      key: _stack,
      // DSN-040: the backdrop runs on under the floating sidebar.
      clipBehavior: Clip.none,
      children: [
        PositionedDirectional(
          top: 0,
          start: -ShellBleed.startOf(context),
          end: 0,
          // DSN-061: on a TV it stands exactly where Home had it, and does
          // not move between the two; its end goes under the next shelf.
          height: d.isTv ? screen.height : heroHeight,
          // DSN-053: the picture is the lamp of the page.
          child: ArtRoomSource(
            backdropUrl:
                (widget.art ?? DetailArt.of(context, widget.item)).backdropUrl,
            posterUrl:
                (widget.art ?? DetailArt.of(context, widget.item)).posterUrl,
            seed: widget.item.id,
            // Drawn again by the shell in the strip under the panel.
            child: trailer == null
                ? ShellBleedArt(
                    under: DetailBackdrop(
                      item: widget.item,
                      art: widget.art,
                      still: true,
                      high: widget.strip,
                    ),
                    child: DetailBackdrop(
                      item: widget.item,
                      art: widget.art,
                      high: widget.strip,
                    ),
                  )
                : ListenableBuilder(
                    listenable: trailer,
                    builder: (context, _) {
                      final mode = trailer.mode;
                      final s = trailer.surface;
                      // UI-066: the trailer plays over the show's backdrop,
                      // not the selected season's.
                      final onStage =
                          s != null &&
                          (mode == TrailerBannerMode.fullBleed ||
                              mode == TrailerBannerMode.framed);
                      final art = onStage ? null : widget.art;
                      final backdrop = DetailBackdrop(
                        item: widget.item,
                        art: art,
                        high: widget.strip,
                        moving: trailer.backdropMoves,
                        video: mode == TrailerBannerMode.fullBleed && s != null
                            ? s
                            : null,
                      );
                      // Phones and desktops: a tap on the banner opens the
                      // trailer (TVs: «вверх»).
                      final banner = d.isTv || trailer.trailer == null
                          ? backdrop
                          : GestureDetector(
                              key: const ValueKey('trailer-banner-tap'),
                              behavior: HitTestBehavior.opaque,
                              // Screen readers use the «Трейлер» button.
                              excludeFromSemantics: true,
                              onTap: () => trailer.openFullScreen(context),
                              child: backdrop,
                            );
                      // The trailer's moving picture leaves the still one
                      // there (the seam hides under the panel's edge).
                      return ShellBleedArt(
                        under: DetailBackdrop(
                          item: widget.item,
                          art: art,
                          still: true,
                          high: widget.strip,
                        ),
                        child: banner,
                      );
                    },
                  ),
          ),
        ),
        if (trailer != null && frame != null)
          ListenableBuilder(
            listenable: trailer,
            builder: (context, _) => trailer.mode == TrailerBannerMode.framed
                ? Positioned.fromRect(
                    rect: frame!,
                    child: TrailerFrame(trailer: trailer),
                  )
                : const SizedBox.shrink(),
          ),
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: wordsHeight),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              topPad,
              d.pageInsets.right,
              d.isTv ? 8 : 12,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onFocusChange: (has) => _onFocus(has, d.isTv),
                  child: FilmWords(
                    key: _info,
                    // DSN-030: the poster beside the title on tablets and
                    // desktops. Not on phones (the title runs across the
                    // artwork) and not on TVs: there the backdrop is the
                    // picture, and the actions must stay above the seasons
                    // and episodes, so «down» from them lands on the first
                    // episode, not on one to the right.
                    // DSN-053: and only where the page has no wide picture:
                    // the poster became the page, it is not shown twice.
                    child:
                        d.isCompact(context) ||
                            d.isTv ||
                            !widget.poster ||
                            (widget.item.backdropUrl ?? '').isNotEmpty
                        ? widget.child
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              DetailPoster(
                                item: widget.item,
                                url: widget.art?.posterUrl,
                              ),
                              SizedBox(width: d.isTv ? 28 : 32),
                              Flexible(child: widget.child),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
    return hero;
  }
}

/// Backdrop with scrims from the left and the top (01 §4.5
/// scrim/gradient) that fades out at the bottom into the page's ambient
/// light (DSN-030: no opaque band, the backdrop light shows through). A
/// trailer (own or server file) plays between the backdrop and the scrims;
/// without one the backdrop may slowly move (UI-036).
class DetailBackdrop extends StatelessWidget {
  const DetailBackdrop({
    super.key,
    required this.item,
    this.moving = false,
    this.video,
    this.still = false,
    this.high = false,
    this.art,
  });
  final LibraryItem item;

  /// The words stand over its middle ([HeroScrim.high]).
  final bool high;
  final bool moving;
  final TrailerSurface? video;

  /// The art to show instead of the item's (UI-066: the selected season);
  /// a new one cross-fades in.
  final DetailArt? art;

  /// The copy the shell draws under its panel (DSN-040): the picture
  /// alone, never moving.
  final bool still;

  static bool _has(String? url) => url != null && url.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    // DSN-040: edge to edge at any window shape; a narrower picture is
    // continued in its own colours (a poster when there is no backdrop).
    final a = this.art ?? DetailArt.of(context, item);
    final art = ArtCrossFade(
      artKey: a.backdropUrl ?? a.posterUrl,
      child: TvTamed(
        url: _has(a.backdropUrl) ? a.backdropUrl : a.posterUrl,
        seed: item.id,
        child: TvRaised(
          id: item.id,
          url: a.backdropUrl,
          child: HeroArt(
            backdropUrl: a.backdropUrl,
            posterUrl: a.posterUrl,
            seed: item.id,
          ),
        ),
      ),
    );
    final v = video;
    return HeroFadeOut(
      from: .62,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (still)
            ClipRect(child: art)
          else
            // Only a picture moves: the icon that stands in for a missing
            // one would wander over the title.
            LiveBackdrop(
              moving: moving && (_has(a.backdropUrl) || _has(a.posterUrl)),
              child: art,
            ),
          if (v != null)
            ValueListenableBuilder<bool>(
              valueListenable: v.showing,
              builder: (context, showing, child) => AnimatedOpacity(
                key: const ValueKey('trailer-banner-video'),
                opacity: showing ? 1 : 0,
                duration: const Duration(milliseconds: 700),
                child: child,
              ),
              child: v.build(context),
            ),
          HeroScrim(words: detailWordsWidth(context, item), high: high),
        ],
      ),
    );
  }
}

/// The poster beside the title of a Detail page (DSN-030): the card radius
/// and a soft shadow, as if lifted off the backdrop.
class DetailPoster extends StatelessWidget {
  const DetailPoster({super.key, required this.item, this.url});
  final LibraryItem item;

  /// The poster to show instead of the item's (UI-066: the selected
  /// season's); a new one cross-fades in.
  final String? url;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final w = d.isTv ? 170.0 : 200.0;
    final radius = BorderRadius.circular(d.cardRadius);
    final url = this.url ?? posterOf(context, item);
    return Container(
      key: const ValueKey('detail-poster'),
      width: w,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: KColors.sunken.withValues(alpha: .35),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: AspectRatio(
          aspectRatio: 2 / 3,
          child: ExcludeSemantics(
            child: ArtCrossFade(
              artKey: url,
              child: PosterArt(
                item: item,
                url: url,
                subtitle: item.year?.toString(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The page of a movie or a show: «Назад» stays in its corner while [child]
/// scrolls under it (BUG-244).
class DetailPageBody extends StatefulWidget {
  const DetailPageBody({super.key, required this.child});
  final Widget child;

  @override
  State<DetailPageBody> createState() => _DetailPageBodyState();
}

class _DetailPageBodyState extends State<DetailPageBody> with WantsBarBack {
  /// How dark the page is behind «Назад»: it follows the finger, from the
  /// picture at rest to the words that would run through the button.
  final _shade = ValueNotifier<double>(0);

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis == Axis.vertical && n.depth == 0) {
      _shade.value = ((n.metrics.pixels - 40) / 120).clamp(0.0, 1.0);
    }
    return false;
  }

  @override
  void dispose() {
    _shade.dispose();
    super.dispose();
  }

  /// Up from the first row of a scrolled page: «Назад» stays over the page
  /// and may lie beside that row, out of reach. The page goes to its top
  /// first, then the focus goes up.
  KeyEventResult _up(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final node = FocusManager.instance.primaryFocus;
    final ctx = node?.context;
    if (node == null || ctx == null || !ctx.mounted) {
      return KeyEventResult.ignored;
    }
    final page = Scrollable.maybeOf(ctx, axis: Axis.vertical)?.position;
    if (page == null || page.pixels <= page.minScrollExtent) {
      return KeyEventResult.ignored;
    }
    final above = node.nearestScope?.traversalDescendants.any(
      (n) =>
          !identical(n, node) &&
          (n.context?.mounted ?? false) &&
          Scrollable.maybeOf(n.context!, axis: Axis.vertical)?.position ==
              page &&
          n.rect.bottom <= node.rect.top,
    );
    if (above ?? true) return KeyEventResult.ignored;
    page.jumpTo(page.minScrollExtent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (node.hasPrimaryFocus) node.focusInDirection(TraversalDirection.up);
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    // DSN-053: under the floating bar the button stands in its row.
    if (d.isTv ||
        BarBack.maybeOf(context) != null ||
        !Navigator.of(context).canPop()) {
      return widget.child;
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _up,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: widget.child,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: MediaQuery.paddingOf(context).top + 108,
          child: IgnorePointer(
            child: ValueListenableBuilder(
              valueListenable: _shade,
              builder: (context, t, child) => Opacity(opacity: t, child: child),
              child: const PageTopShade(key: ValueKey('detail-top-shade')),
            ),
          ),
        ),
        Positioned(
          left: d.pageInsets.left - 8,
          top: 0,
          child: SafeArea(
            // UI-080: the sides are in pageInsets.
            left: false,
            right: false,
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: GlassBackButton(
                tooltip: context.l10n.commonBack,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The round back button of a Detail page on glass (DSN-030).
class GlassBackButton extends StatelessWidget {
  const GlassBackButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
    this.size = 48,
  });
  final String tooltip;
  final VoidCallback onPressed;
  final double size;

  @override
  Widget build(BuildContext context) => PaGlass(
    level: PaGlassLevel.thin,
    borderRadius: BorderRadius.circular(size / 2),
    child: SizedBox.square(
      dimension: size,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        color: KColors.onArt,
        icon: const BackButtonIcon(),
      ),
    ),
  );
}

/// The widest column of words on the page of a title.
double detailColumnWidth(KDensity d) => d.isTv ? 640 : 700;

/// How far that column reaches from the start edge of the page: a title
/// without a wide picture has its poster before it.
double detailWordsWidth(BuildContext context, LibraryItem item) {
  final d = KDensity.of(context);
  final poster =
      (item.backdropUrl ?? '').isEmpty && !d.isTv && !d.isCompact(context);
  return d.pageInsets.left + detailColumnWidth(d) + (poster ? 232 : 0);
}

/// The one large line of a page with a picture (DSN-053): calm, tight and
/// bigger than anything else on the screen.
TextStyle heroTitleStyle(BuildContext context, {double scale = 1}) {
  final d = KDensity.of(context);
  final base = Theme.of(context).textTheme.displayLarge!;
  final size = base.fontSize! * scale * (d.isCompact(context) ? 1.12 : 1.42);
  return base.copyWith(
    fontSize: size,
    height: 1.04,
    letterSpacing: -size * .026,
  );
}

/// The clearlogo, else the title in the display style.
class DetailTitle extends StatelessWidget {
  const DetailTitle({
    super.key,
    required this.item,
    this.logoUrl,
    this.logoHeight,
    this.style,
    this.centred,
    this.textKey = const ValueKey('detail-title'),
  });
  final LibraryItem item;
  final String? logoUrl;

  /// Smaller logo and text for a banner over a list (BUG-203); by default
  /// the sizes of a Detail page.
  final double? logoHeight;
  final TextStyle? style;
  final bool? centred;
  final Key textKey;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    // DSN-046: on a phone the title stands centred under the picture.
    final centred = this.centred ?? d.isCompact(context);
    final text = Text(
      item.title,
      key: textKey,
      style: style ?? heroTitleStyle(context),
      textAlign: centred ? TextAlign.center : null,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final url = logoUrl;
    if (url == null || url.startsWith(kDemoArtScheme)) return text;
    final h = logoHeight ?? (d.isTv ? 120.0 : (d.isPhone ? 80.0 : 110.0));
    final w = d.isPhone ? 280.0 : 440.0;
    return Semantics(
      label: item.title,
      header: true,
      child: ConstrainedBox(
        key: const ValueKey('detail-logo'),
        constraints: BoxConstraints(maxHeight: h, maxWidth: w),
        child: Image(
          image: artworkProvider(url, width: decodeWidth(context, w)),
          fit: BoxFit.contain,
          alignment: centred ? Alignment.center : Alignment.centerLeft,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => text,
        ),
      ),
    );
  }
}

// --------------------------------------------------------------- sections

/// Section heading below the hero.
class DetailSection extends StatelessWidget {
  const DetailSection({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return FilmWords(
      child: Padding(
        padding: EdgeInsets.only(top: d.isTv ? 28 : 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(
                left: d.pageInsets.left,
                right: d.pageInsets.right,
                bottom: d.isTv ? 6 : 10,
              ),
              child: Semantics(
                container: true,
                header: true,
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

/// Crew job in the user's language, else as the provider writes it.
String jobLabel(AppLocalizations l, String job) => switch (job) {
  'Director' => l.detailJobDirector, // l10n-ignore
  'Screenplay' => l.detailJobScreenplay, // l10n-ignore
  'Writer' => l.detailJobWriter, // l10n-ignore
  'Novel' => l.detailJobNovel, // l10n-ignore
  'Original Music Composer' => l.detailJobComposer, // l10n-ignore
  'Director of Photography' => l.detailJobCinematography, // l10n-ignore
  _ => job,
};

/// Cast and crew as round photos with name and role. [onPerson] opens the
/// page of one (null: the cards only take focus).
class CreditsRow extends StatelessWidget {
  const CreditsRow({super.key, required this.credits, this.onPerson});
  final List<CreditPerson> credits;
  final ValueChanged<CreditPerson>? onPerson;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final size = _photoOf(d);
    // The words stand under the face from its start edge, the first name over
    // the last one: nothing hangs over the margin of the page, and a long
    // name is whole. Large text gets a wider place.
    final width = _widthOf(context);
    return SizedBox(
      height: _heightOf(context),
      // DSN-030: a card row (the focused photo is drawn over its
      // neighbours).
      child: PaCardRow(
        key: const ValueKey('detail-credits'),
        padding: EdgeInsets.only(
          left: d.pageInsets.left,
          right: d.pageInsets.right,
          top: d.isTv ? 10 : 4,
        ),
        gap: d.gap * .5,
        children: [for (final p in credits) _person(context, p, size, width)],
      ),
    );
  }

  static double _photoOf(KDensity d) => d.isTv ? 96 : (d.isPhone ? 76 : 92);

  static double _widthOf(BuildContext context) {
    final size = _photoOf(KDensity.of(context));
    final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
    return size + 28 + (scale - 1).clamp(0.0, 1.0) * size;
  }

  /// Three lines grow with the system text size (QA-009).
  static double _heightOf(BuildContext context) {
    final d = KDensity.of(context);
    return _photoOf(d) +
        (d.isTv ? 20 : 14) +
        MediaQuery.textScalerOf(context).scale(d.type.caption) * 4.7 +
        8;
  }

  Widget _person(
    BuildContext context,
    CreditPerson p,
    double size,
    double width,
  ) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final role = p.crew ? jobLabel(l, p.job ?? '') : (p.character ?? '');
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KFocusable(
            onActivate: onPerson == null ? null : () => onPerson!(p),
            radius: size / 2,
            focusScale: d.focusScaleCard,
            semanticLabel: role.isEmpty ? p.name : '${p.name}, $role',
            builder: (context, _) => SizedBox.square(
              dimension: size,
              // BUG-486: a screen reader says the name and the role once,
              // not the initials and the words below as well.
              child: ExcludeSemantics(
                child: ClipOval(
                  child: PersonPhoto(name: p.name, url: p.photoUrl),
                ),
              ),
            ),
          ),
          SizedBox(height: d.isTv ? 10 : 8),
          ExcludeSemantics(
            child: Text(
              p.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(height: 1.2),
            ),
          ),
          if (role.isNotEmpty)
            ExcludeSemantics(
              child: Text(
                role,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall,
              ),
            ),
        ],
      ),
    );
  }
}

/// The section of [CreditsRow] while the details of a title are read. The
/// page can be read already, so nothing is said.
class CreditsWaiting extends StatelessWidget {
  const CreditsWaiting({super.key});

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final size = CreditsRow._photoOf(d);
    return PaWaiting(
      key: const ValueKey('detail-credits-waiting'),
      child: Padding(
        padding: EdgeInsets.only(top: d.isTv ? 28 : 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: d.pageSides.copyWith(bottom: d.isTv ? 6 : 10),
              child: WaitingLine(width: 170, style: theme.titleLarge),
            ),
            SizedBox(
              height: CreditsRow._heightOf(context),
              child: ListView.separated(
                primary: false,
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.only(
                  left: d.pageInsets.left,
                  top: d.isTv ? 10 : 4,
                ),
                itemCount: 16,
                separatorBuilder: (_, _) => SizedBox(width: d.gap * .5),
                itemBuilder: (context, _) => SizedBox(
                  width: CreditsRow._widthOf(context),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      WaitingShape(width: size, height: size, radius: size),
                      SizedBox(height: d.isTv ? 10 : 8),
                      WaitingLine(width: size * .9, style: theme.titleSmall),
                      WaitingLine(width: size * .6, style: theme.labelSmall),
                    ],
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

/// A person's photo, or the initials on a matte round.
class PersonPhoto extends StatelessWidget {
  const PersonPhoto({super.key, required this.name, this.url});

  final String name;
  final String? url;

  @override
  Widget build(BuildContext context) {
    if (url != null) {
      return Artwork(url: url, seed: name, style: ArtStyle.album);
    }
    final initials = name
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w.characters.first.toUpperCase())
        .join();
    // Lit from above like a matte panel, so a row of people without photos
    // is quiet and still made of round things.
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [KColors.overlay(.14), KColors.overlay(.04)],
        ),
        border: Border.all(color: KColors.overlay(.08)),
      ),
      child: Center(
        child: Text(
          initials,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: KColors.textSecondary,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

String extraKindLabel(AppLocalizations l, MediaExtraKind k) => switch (k) {
  MediaExtraKind.trailer => l.detailExtraTrailer,
  MediaExtraKind.teaser => l.detailExtraTeaser,
  MediaExtraKind.featurette => l.detailExtraFeaturette,
  MediaExtraKind.behindTheScenes => l.detailExtraBehindTheScenes,
  MediaExtraKind.deletedScene => l.detailExtraDeletedScene,
  MediaExtraKind.interview => l.detailExtraInterview,
  MediaExtraKind.short => l.detailExtraShort,
  MediaExtraKind.scene => l.detailExtraScene,
  MediaExtraKind.discTitle => l.detailExtraDiscTitle,
  MediaExtraKind.other => l.detailExtraOther,
};

/// How a file next to the film says what it is: `Film (2019)-trailer`.
final _extraSuffix = RegExp(
  r'[\s._-]*\b(trailer|teaser|featurette|behindthescenes|deleted|'
  r'deletedscene|interview|short|scene|clip|other)\s*\d*$',
  caseSensitive: false,
);
final _yearInBrackets = RegExp(r'[\s._]*[(\[](19|20)\d\d[)\]].*$');
final _notWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// The name of [extra] of [item]: its file name, unless that only repeats
/// the title (BUG-480): the page names the film already, so such a file is
/// called by its kind.
String extraTitle(AppLocalizations l, LibraryItem item, MediaExtra extra) {
  final file = extra.title;
  final suffix = _extraSuffix.firstMatch(file);
  if (suffix == null) return file;
  final cut = file.substring(0, suffix.start);
  final name = cut.replaceFirst(_yearInBrackets, '');
  String plain(String s) => s.toLowerCase().replaceAll(_notWord, '');
  // A year in brackets is part of a film's name, in whatever language.
  final repeats =
      name != cut ||
      plain(name).isEmpty ||
      [item.title, ?item.originalTitle].any((t) => plain(t) == plain(name));
  if (repeats) return extraKindLabel(l, extra.kind);
  // `-featurette` marks the kind; the same word in a name belongs to it.
  return suffix[0]!.startsWith('-') ? cut : file;
}

/// Extras as 16:9 cards; they play without saving progress.
class ExtrasRow extends StatelessWidget {
  const ExtrasRow({super.key, required this.item, required this.extras});
  final LibraryItem item;
  final List<MediaExtra> extras;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final width = d.landscapeWidth;
    return SizedBox(
      key: const ValueKey('detail-extras'),
      height:
          width * 9 / 16 +
          cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
          (d.isTv ? 14 : 8),
      child: PaCardRow(
        padding: EdgeInsets.only(
          left: d.pageInsets.left,
          right: d.pageInsets.right,
          top: d.isTv ? 10 : 4,
        ),
        gap: d.gap,
        children: [
          for (final (e, title) in [
            for (final e in extras) (e, extraTitle(l, item, e)),
          ])
            LandscapeCard(
              seed: '${item.id}/${e.title}',
              title: title,
              subtitle: [
                if (title != extraKindLabel(l, e.kind))
                  extraKindLabel(l, e.kind),
                formatRuntime(l, e.durationMs),
              ].where((s) => s.isNotEmpty).join('  ·  '),
              imageUrl: item.backdropUrl,
              width: width,
              onTap: () => playExtra(context, item, e),
            ),
        ],
      ),
    );
  }
}

/// Plays an extra of [item] in the fullscreen player, without progress.
Future<void> playExtra(
  BuildContext context,
  LibraryItem item,
  MediaExtra extra,
) async {
  final services = Services.read(context);
  VideoOpening.drop(forVideo: true);
  services.music.pause();
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PlayerScreen(
        filmHaptics: true,
        request: PlayRequest(
          uri: extra.playbackUri,
          title: '${item.title}  ${extraTitle(context.l10n, item, extra)}',
          artworkUri: item.backdropUrl,
          artworkLater: () => item.posterUrl,
          durationMs: extra.durationMs,
        ),
        engineFactory: services.playerEngineFactory,
        onProgress: (_, _) {},
        subtitleSettings: services.subtitleSettings,
        subtitleLanguages: services.subtitleLanguages,
        seekStep: Duration(seconds: services.skipSeconds.value),
      ),
    ),
  );
}

/// The other movies of a collection as posters.
class CollectionRow extends StatelessWidget {
  const CollectionRow({
    super.key,
    required this.items,
    required this.current,
    required this.onOpen,
    this.onMenu,
  });
  final List<LibraryItem> items;
  final String current;
  final ValueChanged<LibraryItem> onOpen;

  /// The menu of another movie at a global position; the [current] one has
  /// the menu of its page.
  final void Function(LibraryItem item, Offset position)? onMenu;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final width = d.posterWidth;
    return SizedBox(
      key: const ValueKey('detail-collection'),
      height:
          width * 3 / 2 +
          cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
          (d.isTv ? 14 : 8),
      child: PaCardRow(
        padding: EdgeInsets.only(
          left: d.pageInsets.left,
          right: d.pageInsets.right,
          top: d.isTv ? 10 : 4,
        ),
        gap: d.gap,
        children: [
          for (final it in items)
            PosterCard(
              item: it,
              width: width,
              onTap: it.id == current ? null : () => onOpen(it),
              onContextMenu: it.id == current || onMenu == null
                  ? null
                  : (at) => onMenu!(it, at),
            ),
        ],
      ),
    );
  }
}

// --------------------------------------------------------------- tech info

String formatSize(AppLocalizations l, Locale locale, int bytes) {
  final tag = locale.toLanguageTag();
  if (bytes >= 1000 * 1000 * 1000) {
    return l.detailSizeGb(NumberFormat('0.0#', tag).format(bytes / 1e9));
  }
  final mb = bytes / 1e6;
  // A short clip is not «0 МБ».
  if (mb < 10) {
    return l.detailSizeMb(NumberFormat('0.#', tag).format(math.max(mb, 0.1)));
  }
  return l.detailSizeMb(NumberFormat('0', tag).format(mb));
}

/// `HEVC Main 10 · 3840×1600 · 10-bit · 23.976 fps · Dolby Vision, HDR10`.
String videoLine(AppLocalizations l, Locale locale, TechInfo t) {
  final parts = <String>[
    if (t.videoCodec case final c?)
      [c.toUpperCase(), ?t.videoProfile].join(' '),
    if (t.width != null && t.height != null) '${t.width}×${t.height}',
    if (t.bitDepth case final b?) l.detailTechBitDepth(b),
    if (t.frameRate case final f?)
      l.detailTechFps(NumberFormat('0.###', locale.toLanguageTag()).format(f)),
    if (t.hdr.isNotEmpty) t.hdr.map(hdrLabel).join(', '),
  ];
  // A number stays on one line with its unit.
  return [for (final p in parts) p.replaceAll(' ', '\u00a0')].join('  ·  ');
}

String _languages(AppLocalizations l, List<String> codes) => codes.isEmpty
    ? l.detailTechNone
    : codes.map((c) => c.toUpperCase()).join(', ');

/// Container, size, duration, video, audio and subtitle tracks of the file
/// the item plays, and its path. [folded]: one line with the main facts, the
/// rest opens in its place (DSN-054): few people need it.
class TechInfoSection extends StatefulWidget {
  const TechInfoSection({
    super.key,
    required this.item,
    this.tech,
    this.version,
    this.notProbedHint = false,
    this.folded = false,
  });
  final bool folded;
  final LibraryItem item;
  final TechInfo? tech;
  final MediaVersion? version;

  /// Say that the file has not been probed yet (libraries that probe).
  final bool notProbedHint;

  @override
  State<TechInfoSection> createState() => _TechInfoSectionState();
}

class _TechInfoSectionState extends State<TechInfoSection> {
  late bool _open = !widget.folded;

  void _toggle() {
    setState(() => _open = !_open);
    // Nothing below the line takes the focus of a remote: the page brings the
    // facts into the picture by itself (BUG-690).
    final focus = FocusManager.instance.primaryFocus;
    if (_open && focus != null && KDensity.of(context).isTv) wholeOnTv(focus);
  }

  /// «MKV · 9,8 ГБ · 1080p · HEVC»: what tells one file from another.
  String _summary(AppLocalizations l, Locale locale) {
    final t = widget.tech;
    final version = widget.version;
    final path = t?.filePath ?? version?.filePath ?? widget.item.filePath;
    final size = t?.sizeBytes ?? version?.sizeBytes ?? 0;
    final res = resolutionLabel(t?.width, t?.height) ?? version?.resolution;
    return [
      if (t?.container case final c?) (containerOf(c, path) ?? c).toUpperCase(),
      if (size > 0) formatSize(l, locale, size),
      ?res,
      if (t?.videoCodec case final c?) c.toUpperCase(),
    ].where((s) => s.isNotEmpty).join('  ·  ');
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final version = widget.version;
    final d = KDensity.of(context);
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    final t = widget.tech;
    final rows = <(String, String)>[
      if (version != null && item.versionCount > 1)
        (l.detailTechVersion, version.label),
      (
        l.detailTechFile,
        displayFilePath(l, t?.filePath ?? version?.filePath ?? item.filePath),
      ),
      if (t?.container case final c?)
        (
          l.detailTechContainer,
          (containerOf(c, t?.filePath ?? item.filePath) ?? c).toUpperCase(),
        ),
      if ((t?.sizeBytes ?? version?.sizeBytes ?? 0) > 0)
        (
          l.detailTechSize,
          formatSize(l, locale, t?.sizeBytes ?? version!.sizeBytes),
        ),
      if (formatRuntime(l, t?.durationMs ?? item.durationMs) case final r
          when r.isNotEmpty)
        (l.detailTechDuration, r),
      if (t != null && videoLine(l, locale, t).isNotEmpty)
        (l.detailTechVideo, videoLine(l, locale, t)),
      if (t != null &&
          (t.audioFormats.isNotEmpty || t.audioLanguages.isNotEmpty))
        (
          l.detailTechAudio,
          [
            if (t.audioFormats.isNotEmpty)
              t.audioFormats
                  .map((a) => audioLabel(a) ?? a.toUpperCase())
                  .join(', '),
            if (t.audioLanguages.isNotEmpty) _languages(l, t.audioLanguages),
          ].join('  ·  '),
        ),
      if (t != null)
        (l.detailTechSubtitles, _languages(l, t.subtitleLanguages)),
    ];
    final labelW = d.isPhone ? 96.0 : 150.0;
    final inset = d.isPhone ? 16.0 : 20.0;
    final table = Padding(
      padding: EdgeInsets.fromLTRB(
        inset,
        // The line above is a white slab under the focus of a remote.
        widget.folded ? (d.isTv ? 12 : 4) : (d.isPhone ? 14 : 18),
        inset,
        d.isPhone ? 8 : 12,
      ),
      child: _techRows(context, rows, labelW, t),
    );
    final summary = _summary(l, locale);
    return Padding(
      key: const ValueKey('detail-tech'),
      padding: EdgeInsets.only(
        left: d.pageInsets.left,
        right: d.pageInsets.right,
      ),
      // DSN-053: the file's facts on a matte panel.
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: SeenTogether(
            child: KPanel(
              borderRadius: BorderRadius.circular(d.panelRadius),
              child: !widget.folded
                  ? table
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _TechFold(
                          open: _open,
                          summary: summary.isEmpty ? l.detailTechFile : summary,
                          inset: inset,
                          onTap: _toggle,
                        ),
                        PaAnimatedSize(
                          // On a TV the page moves instead: it needs the height.
                          duration:
                              d.isTv || MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 280),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: _open
                              ? table
                              : const SizedBox(width: double.infinity),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _techRows(
    BuildContext context,
    List<(String, String)> rows,
    double labelW,
    TechInfo? t,
  ) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (k, v) in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                SizedBox(
                  width: labelW,
                  child: Text(
                    k,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: KColors.textTertiary,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    v,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: KColors.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        WaysRow(item: widget.item, version: widget.version, labelWidth: labelW),
        if (t == null && widget.notProbedHint)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              l.detailTechNotProbed,
              style: theme.textTheme.labelSmall?.copyWith(
                color: KColors.textTertiary,
              ),
            ),
          ),
      ],
    );
  }
}

/// The line a folded [TechInfoSection] is: its main facts and an arrow that
/// turns when the rest is open.
class _TechFold extends StatelessWidget {
  const _TechFold({
    required this.open,
    required this.summary,
    required this.inset,
    required this.onTap,
  });

  final bool open;
  final String summary;
  final double inset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Semantics(
      expanded: open,
      child: KFocusable(
        key: const ValueKey('detail-tech-fold'),
        onActivate: onTap,
        light: false,
        // The white row is the focus: a line round it would touch the edge.
        frame: false,
        focusScale: 1,
        radius: d.panelRadius,
        semanticLabel: summary,
        builder: (context, focused) {
          final fg = focused ? KColors.focusLabel : KColors.textPrimary;
          return AnimatedContainer(
            duration: KMotion.focus,
            color: focused ? KColors.focusFill : Colors.transparent,
            constraints: const BoxConstraints(minHeight: 52),
            padding: EdgeInsets.fromLTRB(inset, 10, inset - 4, 10),
            child: ExcludeSemantics(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      summary,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: fg,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  AnimatedRotation(
                    turns: open ? .5 : 0,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 280),
                    curve: Curves.easeOutCubic,
                    child: Icon(Icons.expand_more_rounded, color: fg),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
