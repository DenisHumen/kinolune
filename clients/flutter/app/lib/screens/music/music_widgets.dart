// SPDX-License-Identifier: MPL-2.0
//
// Building blocks of the music screens (MUS-004): track rows, the format
// badge, artist tiles, rows and grids of albums, and the page header shared
// by the album, artist, list and audiobook pages.
//
// DSN-054: the cover is the lamp. On a page of one thing it stands large
// and lights the room ([CoverPageHeader], [CoverHero]); the track that plays
// is lit by the same cover in every list.

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;
import 'package:pa_player/pa_player.dart' show CoverColour, PlayingLevel;

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../offline/offline_ui.dart';
import '../../services/app_services.dart';
import '../../shell/film_route.dart';
import '../../shell/glass_nav_bar.dart' show BarBack;
import '../../theme/kinolune_theme.dart';
import '../../widgets/art_room.dart';
import '../../widgets/anchored_grid.dart';
import '../../widgets/artwork.dart';
import '../../widgets/cards.dart';
import '../../widgets/focusable.dart';
import '../../widgets/format.dart';
import '../../widgets/waiting.dart';
import '../detail_actions.dart' show DetailActionRow;
import '../detail_sections.dart' show DetailPageBody, heroTitleStyle;
import '../../widgets/local_pictures.dart';
import '../../widgets/tv_focus.dart';

/// Album title, or "Unknown album".
String albumTitle(AppLocalizations l, MusicAlbum a) =>
    a.title ?? l.musicUnknownAlbum;

/// Album artist, or "Unknown artist".
String albumArtist(AppLocalizations l, MusicAlbum a) =>
    a.artist ?? l.musicUnknownArtist;

/// A row of a track list: number (or the art, or "playing"), title, artist,
/// format badge and duration.
class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.track,
    required this.onTap,
    this.showArt = false,
    this.number,
    this.subtitle,
    this.badge,
    this.onContextMenu,
  });

  final LibraryItem track;
  final VoidCallback onTap;
  final bool showArt;

  /// Shown instead of the track number (e.g. the rank in "Popular").
  final int? number;

  /// Instead of artist · album.
  final String? subtitle;

  /// Format badge (`FLAC 24/96`).
  final String? badge;

  /// Long press or right click: the track menu.
  final ValueChanged<Offset>? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final music = Services.of(context).music;
    return ListenableBuilder(
      listenable: music,
      builder: (context, _) {
        final current = music.current?.uri == track.playbackUri;
        final artUrl = posterOf(context, track);
        return TrackRow(
          title: track.title,
          subtitle:
              subtitle ??
              [
                track.artist,
                if (showArt) track.album,
              ].whereType<String>().join(' · '),
          number: '${number ?? track.trackNumber ?? ''}',
          art: showArt
              ? Artwork(
                  url: artUrl,
                  seed: albumSeedFor(track),
                  style: ArtStyle.album,
                )
              : null,
          artUrl: artUrl,
          artSeed: albumSeedFor(track),
          badge: badge,
          mark: OfflineBadge(
            itemId: track.id,
            size: 16,
            padding: const EdgeInsets.only(left: 8),
          ),
          trailing: track.durationMs == null
              ? ''
              : formatClock(track.durationMs!),
          current: current,
          playing: current && music.playing,
          onTap: onTap,
          onContextMenu: onContextMenu,
        );
      },
    );
  }
}

/// A row of something to listen to: a track of a list, a chapter of a book.
/// The one that plays is lit from its start by the cover and shows a small
/// moving level.
class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.title,
    required this.onTap,
    this.subtitle = '',
    this.number = '',
    this.art,
    this.artUrl,
    this.artSeed = '',
    this.badge,
    this.mark,
    this.trailing = '',
    this.current = false,
    this.playing = false,
    this.progress,
    this.done = false,
    this.titleLines = 1,
    this.quiet,
    this.onContextMenu,
  });

  final String title;
  final String subtitle;

  /// At the start, without [art].
  final String number;
  final Widget? art;

  /// The cover whose light falls on the current row.
  final String? artUrl;
  final String artSeed;
  final String? badge;

  /// Before the time: «downloaded».
  final Widget? mark;
  final String trailing;

  /// It is the one of the player now, and it sounds.
  final bool current, playing;

  /// How much of the current one was heard, 0..1; null: not shown.
  final double? progress;

  /// Colour of the small words; null: the grey of the palette. On the page
  /// of what plays, lit more than others, the grey is too dark.
  final Color? quiet;

  /// Heard to the end.
  final bool done;
  final int titleLines;
  final VoidCallback onTap;
  final ValueChanged<Offset>? onContextMenu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final radius = BorderRadius.circular(d.controlRadius);
    // The number grows with the text of the system.
    final lead = art != null
        ? 48.0
        : math.max(28.0, MediaQuery.textScalerOf(context).scale(22));
    return KFocusable(
      onActivate: onTap,
      onContextMenu: onContextMenu,
      focusScale: 1.0,
      light: false,
      semanticLabel: title,
      selected: current ? true : null,
      builder: (context, focused) {
        final body = AnimatedContainer(
          duration: KMotion.focus,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: focused ? KColors.hover : Colors.transparent,
            borderRadius: radius,
          ),
          child: Row(
            children: [
              SizedBox(width: lead, child: _lead(context, theme)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExcludeSemantics(
                      child: Text(
                        title,
                        maxLines: titleLines,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: current ? FontWeight.w700 : null,
                        ),
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: quiet,
                        ),
                      ),
                    if (progress case final p?) ...[
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 360),
                        child: KProgressBar(value: p, height: 3),
                      ),
                      const SizedBox(height: 2),
                    ],
                  ],
                ),
              ),
              if (badge != null) ...[
                const SizedBox(width: 8),
                FormatBadge(badge!, compact: true),
              ],
              ?mark,
              const SizedBox(width: 12),
              Text(
                trailing,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: quiet,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );
        if (!current) {
          if (d.isPhone || focused) return body;
          // On a wide page a hairline leads the eye from the title to the
          // time at the other end.
          return CustomPaint(
            painter: _HairlinePainter(
              start: lead + 22,
              color: KColors.overlay(.07),
              direction: Directionality.of(context),
            ),
            child: body,
          );
        }
        return CoverColour(
          uri: artUrl,
          drawn: generatedArtColour(artSeed),
          builder: (context, colour) => DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: AlignmentDirectional.centerStart,
                end: AlignmentDirectional.centerEnd,
                colors: [
                  for (final a in const [.26, .12, .04])
                    colour.withValues(alpha: a * colour.a),
                ],
                stops: const [0, .5, 1],
              ),
            ),
            child: body,
          ),
        );
      },
    );
  }

  Widget _lead(BuildContext context, ThemeData theme) {
    final level = PlayingLevel(playing: playing, color: KColors.textPrimary);
    if (art case final art?) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox.square(
          dimension: 44,
          child: Stack(
            fit: StackFit.expand,
            children: [
              art,
              if (current)
                ColoredBox(
                  color: KColors.sunken.withValues(alpha: .58),
                  child: Center(child: level),
                ),
            ],
          ),
        ),
      );
    }
    if (current) return Align(alignment: Alignment.centerLeft, child: level);
    if (done) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Icon(
          Icons.check_rounded,
          size: 18,
          color: quiet ?? KColors.textSecondary,
        ),
      );
    }
    return Text(
      number,
      style: theme.textTheme.labelMedium?.copyWith(
        color: quiet ?? KColors.textSecondary,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

class _HairlinePainter extends CustomPainter {
  const _HairlinePainter({
    required this.start,
    required this.color,
    required this.direction,
  });

  final double start;
  final Color color;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final ltr = direction == TextDirection.ltr;
    final y = size.height - .5;
    canvas.drawLine(
      Offset(ltr ? start : 10, y),
      Offset(ltr ? size.width - 10 : size.width - start, y),
      Paint()
        ..color = color
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_HairlinePainter old) =>
      old.start != start || old.color != color || old.direction != direction;
}

/// The stream format of an album or track (`FLAC 24/96`); Hi-Res formats are
/// lighter.
class FormatBadge extends StatelessWidget {
  const FormatBadge(
    this.label, {
    super.key,
    this.hiRes = false,
    this.compact = false,
  });

  final String label;
  final bool hiRes;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    // DSN-051: a fact, not a button: a quiet plate without an outline.
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 7 : 10,
        vertical: compact ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: KColors.overlay(hiRes ? .16 : .09),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          // The grey of the palette is too dark for a plate on a lit page.
          color: hiRes
              ? KColors.textPrimary
              : KColors.textPrimary.withValues(alpha: .76),
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// A round artist tile with the name under it.
class ArtistCard extends StatelessWidget {
  const ArtistCard({
    super.key,
    required this.artist,
    required this.width,
    required this.onTap,
  });

  final MusicArtist artist;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    // DSN-054: the page of the artist opens out of the picture.
    BuildContext? picture;
    Widget art() => ClipOval(
      child: Artwork(
        url: coverOf(context, artist.artItem, artist.artUrl),
        seed: artist.artSeed,
        style: ArtStyle.album,
      ),
    );
    void open() {
      FilmOrigin.mark(
        picture,
        artistOrigin(artist.name),
        radius: width / 2,
        art: (_) => art(),
      );
      onTap();
    }

    return SizedBox(
      width: width,
      child: Column(
        children: [
          KFocusable(
            onActivate: open,
            focusScale: d.focusScalePoster,
            radius: 999,
            lift: true,
            semanticLabel: artist.name,
            builder: (context, _) {
              picture = context;
              return AspectRatio(aspectRatio: 1, child: art());
            },
          ),
          // The name opens the page too, as under every other card.
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: open,
            child: Column(
              children: [
                SizedBox(height: d.isTv ? 10 : 8),
                ExcludeSemantics(
                  child: Text(
                    artist.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                Text(
                  context.l10n.musicAlbumCount(artist.albums.length),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The picture of an album: its file and what it is drawn from without one.
typedef CoverArt = ({String url, String seed});

/// The covers a playlist of [items] shows: the first four different ones,
/// or the first one while there are fewer; empty: nothing has a picture.
/// With [context] it is built again when a picture next to a file is found.
List<CoverArt> playlistCovers(
  Iterable<LibraryItem> items, [
  BuildContext? context,
]) {
  final seen = <String>{};
  final covers = <CoverArt>[];
  for (final t in items) {
    final url = (context == null ? t.posterUrl : posterOf(context, t)) ?? '';
    final seed = albumSeedFor(t);
    if (url.isEmpty || !seen.add(url.startsWith(kDemoArtScheme) ? seed : url)) {
      continue;
    }
    covers.add((url: url, seed: seed));
    if (covers.length == 4) return covers;
  }
  return covers.take(1).toList();
}

/// The cover of a playlist (DSN-054): four covers of its music, one, or the
/// picture drawn from its name when nothing in it has any. Null [covers]:
/// they are being read.
class PlaylistArt extends StatelessWidget {
  const PlaylistArt({super.key, required this.name, required this.covers});

  final String name;
  final List<CoverArt>? covers;

  @override
  Widget build(BuildContext context) {
    final covers = this.covers;
    if (covers == null) return ColoredBox(color: KColors.bgElevated);
    if (covers.isEmpty) {
      return Artwork(url: kDemoArtScheme, seed: name, style: ArtStyle.album);
    }
    Widget one(CoverArt c) => SizedBox.expand(
      child: Artwork(url: c.url, seed: c.seed, style: ArtStyle.album),
    );
    if (covers.length < 4) return one(covers.first);
    return Column(
      children: [
        for (final row in [covers.take(2), covers.skip(2).take(2)])
          Expanded(
            child: Row(
              children: [for (final c in row) Expanded(child: one(c))],
            ),
          ),
      ],
    );
  }
}

/// Reads the covers of [playlist] for its card, again when it changes; the
/// old ones stay meanwhile.
class PlaylistCovers extends StatefulWidget {
  const PlaylistCovers({
    super.key,
    required this.music,
    required this.playlist,
    required this.builder,
  });

  final LibraryMusic music;
  final MusicPlaylist playlist;

  /// With the covers, when read, and how many tracks are here: another
  /// device may have put in more (BUG-809).
  final Widget Function(List<CoverArt>? covers, int tracks) builder;

  @override
  State<PlaylistCovers> createState() => _PlaylistCoversState();
}

class _PlaylistCoversState extends State<PlaylistCovers> {
  List<LibraryItem>? _items;
  int? _tracks;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(PlaylistCovers old) {
    super.didUpdateWidget(old);
    // Every change of a playlist sends a new object.
    if (!identical(old.playlist, widget.playlist) ||
        !identical(old.music, widget.music)) {
      _read();
    }
  }

  Future<void> _read() async {
    final asked = ++_asked;
    var items = const <LibraryItem>[];
    int? tracks;
    try {
      items = await widget.music.musicPlaylistItems(widget.playlist.id);
      tracks = items.length;
    } catch (e) {
      // The drawn cover does as well.
      debugPrint('Covers of a playlist not read: ${e.runtimeType}');
    }
    if (!mounted || asked != _asked) return;
    setState(() {
      _items = items;
      _tracks = tracks;
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(switch (_items) {
    final items? => playlistCovers(items, context),
    null => null,
  }, _tracks ?? widget.playlist.trackCount);
}

/// Marks of the pictures pages open out of ([FilmOrigin]).
String coverOrigin(String seed) => 'cover:$seed';
String artistOrigin(String name) => 'artist:$name';

/// Opens the menu of an album at a global position (LIB-029).
typedef AlbumMenuCallback = void Function(MusicAlbum album, Offset position);

/// Height of a [MediaRow] of square cards.
double albumRowHeight(KDensity d, TextScaler scaler) =>
    d.albumWidth + cardCaptionHeight(d, scaler) + (d.isTv ? 12 : 6);

/// A row of albums.
class AlbumRow extends StatelessWidget {
  const AlbumRow({
    super.key,
    required this.title,
    required this.albums,
    required this.onOpen,
    this.onMenu,
    this.onHighlight,
  });

  final String title;
  final List<MusicAlbum> albums;
  final ValueChanged<MusicAlbum> onOpen;

  /// The album the remote stands on (a TV lights the page with it).
  final ValueChanged<MusicAlbum>? onHighlight;

  /// The album menu (LIB-029) at a global position.
  final AlbumMenuCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    return MediaRow(
      title: title,
      itemCount: albums.length,
      height: albumRowHeight(d, MediaQuery.textScalerOf(context)),
      itemBuilder: (context, i) => AlbumCard(
        width: d.albumWidth,
        seed: albums[i].artSeed,
        artUrl: coverOf(context, albums[i].artItem, albums[i].artUrl),
        title: albumTitle(l, albums[i]),
        subtitle: albumArtist(l, albums[i]),
        onTap: () => onOpen(albums[i]),
        onHighlight: onHighlight == null
            ? null
            : (on) {
                if (on) onHighlight!(albums[i]);
              },
        onContextMenu: onMenu == null ? null : (at) => onMenu!(albums[i], at),
      ),
    );
  }
}

/// A grid of albums as a sliver.
class AlbumGrid extends StatelessWidget {
  const AlbumGrid({
    super.key,
    required this.albums,
    required this.onOpen,
    this.onMenu,
  });

  final List<MusicAlbum> albums;
  final ValueChanged<MusicAlbum> onOpen;

  /// The album menu (LIB-029) at a global position.
  final AlbumMenuCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    return AnchoredSliverGrid(
      gridDelegate: CardGridDelegate(
        foldGutter: d.foldGutter,
        minItemWidth: d.albumWidth,
        mainSpacing: 18,
        crossSpacing: d.gap,
        artAspect: 1,
        extraHeight: cardCaptionHeight(d, MediaQuery.textScalerOf(context)),
      ),
      delegate: SliverChildBuilderDelegate(
        (context, i) => LayoutBuilder(
          builder: (context, c) => AlbumCard(
            width: c.maxWidth,
            seed: albums[i].artSeed,
            artUrl: coverOf(context, albums[i].artItem, albums[i].artUrl),
            title: albumTitle(l, albums[i]),
            subtitle: [
              albumArtist(l, albums[i]),
              if (albums[i].year != null) '${albums[i].year}',
            ].join(' · '),
            onTap: () => onOpen(albums[i]),
            onContextMenu: onMenu == null
                ? null
                : (at) => onMenu!(albums[i], at),
          ),
        ),
        childCount: albums.length,
      ),
    );
  }
}

/// The light of a cover on the page: [child] is where the lamp stands.
class CoverRoom extends StatelessWidget {
  const CoverRoom({
    super.key,
    required this.url,
    required this.seed,
    required this.child,
  });

  final String? url;
  final String seed;
  final Widget child;

  @override
  Widget build(BuildContext context) => ArtRoomSource(
    backdropUrl: null,
    // An album without a file has a drawn cover of its own colour.
    posterUrl: (url ?? '').isEmpty ? kDemoArtScheme : url,
    seed: seed,
    child: child,
  );
}

/// Soft shadow under a large cover: it stands off the lit wall.
class LiftedCover extends StatelessWidget {
  const LiftedCover({
    super.key,
    required this.size,
    required this.child,
    this.radius,
  });

  final double size;
  final double? radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius ?? coverRadius(size));
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [
          BoxShadow(
            color: KColors.sunken.withValues(alpha: .6),
            blurRadius: size * .18,
            spreadRadius: -size * .03,
            offset: Offset(0, size * .07),
          ),
        ],
      ),
      child: ClipRRect(borderRadius: r, child: child),
    );
  }

  /// Corners of a cover of [size]: one family from the list to the player.
  static double coverRadius(double size) => (size * .05).clamp(8.0, 22.0);
}

/// Header of the album, artist, list and book pages: the cover, the title in
/// the largest type of the app, a line of facts, plates, the one white action
/// and the quiet round ones; a column in the hand. The cover lights the page.
class CoverPageHeader extends StatelessWidget {
  const CoverPageHeader({
    super.key,
    required this.art,
    required this.artUrl,
    required this.artSeed,
    required this.title,
    required this.facts,
    required this.primary,
    this.overline,
    this.link,
    this.round = const [],
    this.badges = const [],
    this.details,
    this.circle = false,
    this.aside = false,
  });

  /// A TV: a column of its own beside the list (DSN-071).
  final bool aside;

  CoverPageHeader _asAside() => CoverPageHeader(
    key: key,
    art: art,
    artUrl: artUrl,
    artSeed: artSeed,
    overline: overline,
    title: title,
    link: link,
    facts: facts,
    primary: primary,
    round: round,
    badges: badges,
    details: details,
    circle: circle,
    aside: true,
  );

  final Widget art;
  final String? artUrl;
  final String artSeed;

  /// The picture of a person is round.
  final bool circle;

  /// What kind of page it is, where the picture and the title do not say it.
  final String? overline;
  final String title;

  /// Under the title: who it is by, opens their page.
  final Widget? link;
  final String facts;

  /// A second line of facts: genres, label, active years (META-021).
  final String? details;
  final List<Widget> badges;
  final Widget primary;
  final List<Widget> round;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final page = MediaQuery.sizeOf(context);
    // A phone on its side has the width to put the words beside the cover.
    final compact = !aside && CoverHero.stacked(context);
    final side = !compact && d.isCompact(context);
    final size = aside
        ? math.min(240.0, page.height * .44)
        : compact
        ? math.min(page.width * .66, math.max(180.0, page.height * .36))
        : side
        ? page.height * .5
        : (d.isTv ? 216.0 : math.min(300.0, page.height * .36));
    final align = compact ? TextAlign.center : TextAlign.start;
    final quiet = theme.textTheme.labelMedium?.copyWith(
      color: KColors.textSecondary,
      height: 1.45,
    );
    final actions = compact
        ? SizedBox(
            width: double.infinity,
            child: DetailActionRow(primary: primary, round: round),
          )
        : DetailActionRow(primary: primary, round: round, oneRow: true);
    final words = Column(
      crossAxisAlignment: compact
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (overline case final o? when o.isNotEmpty) ...[
          Text(o, style: quiet, textAlign: align),
          const SizedBox(height: 6),
        ],
        Semantics(
          header: true,
          child: Text(
            title,
            key: const ValueKey('music-header-title'),
            style: heroTitleStyle(
              context,
              scale: side ? .62 : (aside ? .58 : (d.isTv ? .72 : .84)),
            ),
            maxLines: aside ? 2 : 3,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
          ),
        ),
        if (link case final link?)
          Padding(padding: const EdgeInsets.only(top: 4), child: link)
        else
          const SizedBox(height: 8),
        Text(facts, style: quiet, textAlign: align),
        if (!aside && details != null && details!.isNotEmpty)
          Text(
            details!,
            key: const ValueKey('music-header-details'),
            style: quiet,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: align,
          ),
        if (badges.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: badges),
        ],
        if (!aside) ...[const SizedBox(height: 20), actions],
      ],
    );
    final radius = circle ? size / 2 : LiftedCover.coverRadius(size);
    final cover = LiftedCover(
      size: size,
      radius: radius,
      child: FilmLanding(
        radius: radius,
        child: ExcludeSemantics(child: art),
      ),
    );
    if (aside) {
      return CoverRoom(
        url: artUrl,
        seed: artSeed,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            cover,
            const SizedBox(height: 14),
            Expanded(
              // A long title or large text gives way: the buttons stay.
              child: LayoutBuilder(
                builder: (context, box) => FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: box.maxWidth,
                    child: FilmWords(child: words),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            FilmWords(child: actions),
          ],
        ),
      );
    }
    return CoverRoom(
      url: artUrl,
      seed: artSeed,
      child: Padding(
        padding: musicPagePadding(d, bottom: compact ? 20 : 28),
        child: compact
            ? Column(
                children: [
                  cover,
                  const SizedBox(height: 26),
                  FilmWords(child: words),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  cover,
                  SizedBox(width: side ? 24 : (d.isTv ? 32 : 40)),
                  Expanded(
                    child: FilmWords(
                      // On the foot of the cover; words taller than it begin
                      // at its top and do not rise into the navigation.
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: size),
                        child: words,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Words that open something and look like words: the artist of an album.
class HeaderLink extends StatelessWidget {
  const HeaderLink({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleLarge;
    final onTap = this.onTap;
    if (onTap == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: style,
        ),
      );
    }
    return KFocusable(
      onActivate: onTap,
      focusScale: 1,
      radius: 999,
      light: false,
      semanticLabel: label,
      builder: (context, focused) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: ExcludeSemantics(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: (style?.fontSize ?? 20) * 1.1,
              color: KColors.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

/// The top of a listening shelf: what to go on with, large, with the one
/// white button; its cover lights the page (DSN-054).
class CoverHero extends StatelessWidget {
  const CoverHero({
    super.key,
    required this.url,
    required this.seed,
    required this.overline,
    required this.title,
    required this.subtitle,
    required this.primary,
    this.actions = const [],
    this.detail,
    this.onOpen,
    this.onMenu,
  });

  final String? url;
  final String seed;
  final String overline;
  final String title;
  final String subtitle;

  /// A second quiet line (the chapter of a book).
  final String? detail;
  final Widget primary;
  final List<Widget> actions;

  /// The cover opens the page of the thing.
  final VoidCallback? onOpen;
  final ValueChanged<Offset>? onMenu;

  /// The button lies under the cover, as wide as the page; a phone on its
  /// side has the width to put it beside.
  static bool stacked(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 620;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final page = MediaQuery.sizeOf(context);
    final large = MediaQuery.textScalerOf(context).scale(10) > 13.5;
    final compact = stacked(context);
    final small = compact || d.isCompact(context);
    final size = small
        ? math.min(148.0, page.width * .36)
        : (d.isTv ? 190.0 : 232.0);
    final radius = LiftedCover.coverRadius(size);
    Widget art() => Artwork(url: url, seed: seed, style: ArtStyle.album);
    BuildContext? picture;
    // A stop of its own: a screen reader would read the words beside it as a
    // part of its name.
    final cover = Semantics(
      container: true,
      child: KFocusable(
        key: const ValueKey('cover-hero-art'),
        onActivate: onOpen == null
            ? null
            : () {
                FilmOrigin.mark(
                  picture,
                  coverOrigin(seed),
                  radius: radius,
                  art: (_) => art(),
                );
                onOpen!();
              },
        onContextMenu: onMenu,
        radius: radius,
        lift: true,
        // On a TV the button beside it is the way in.
        focusable: !d.isTv,
        semanticLabel: title,
        builder: (context, _) {
          picture = context;
          return LiftedCover(size: size, child: art());
        },
      ),
    );
    final quiet = theme.textTheme.labelMedium?.copyWith(
      color: KColors.textSecondary,
      height: 1.4,
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(overline, style: quiet),
        const SizedBox(height: 4),
        Text(
          title,
          key: const ValueKey('cover-hero-title'),
          maxLines: compact ? 3 : 2,
          overflow: TextOverflow.ellipsis,
          style: heroTitleStyle(
            context,
            scale: small ? .62 : (d.isTv ? .66 : .74),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium,
        ),
        if (detail case final t? when t.isNotEmpty)
          Text(t, maxLines: 2, overflow: TextOverflow.ellipsis, style: quiet),
      ],
    );
    final buttons = Wrap(
      spacing: d.isTv ? 18 : 12,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [primary, ...actions],
    );
    return CoverRoom(
      url: url,
      seed: seed,
      child: Padding(
        padding: musicPagePadding(d, bottom: d.rowGap),
        child: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (large) ...[
                    Align(alignment: Alignment.centerLeft, child: cover),
                    const SizedBox(height: 16),
                    words,
                  ] else
                    Row(
                      children: [
                        cover,
                        const SizedBox(width: 18),
                        Expanded(child: words),
                      ],
                    ),
                  const SizedBox(height: 20),
                  primary,
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Wrap(spacing: 10, runSpacing: 10, children: actions),
                  ],
                ],
              )
            : Row(
                children: [
                  cover,
                  SizedBox(width: d.isTv ? 30 : (small ? 24 : 36)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        words,
                        SizedBox(height: d.isTv || small ? 16 : 22),
                        buttons,
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// The shapes of a shelf that is being read (DSN-054): quiet plates in the
/// places of the hero and a row of covers.
class CoverShelfShape extends StatelessWidget {
  const CoverShelfShape({super.key, this.tabs = false});

  /// The section has a switch above the hero.
  final bool tabs;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final compact = d.isCompact(context);
    final hero = compact ? 140.0 : (d.isTv ? 190.0 : 232.0);
    Widget plate(double w, double h, [double? r]) =>
        WaitingShape(width: w, height: h, radius: r);
    return PaWaiting(
      key: const ValueKey('cover-shelf-shape'),
      label: context.l10n.libraryWaiting,
      child: ClipRect(
        child: Padding(
          padding: musicPagePadding(d),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (tabs) ...[
                plate(compact ? 330 : 640, d.isTv ? 48 : 40, 999),
                SizedBox(height: d.isTv ? 16 : 22),
              ],
              Row(
                children: [
                  plate(hero, hero, LiftedCover.coverRadius(hero)),
                  const SizedBox(width: 24),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        plate(90, 12, 6),
                        const SizedBox(height: 14),
                        plate(compact ? 150 : 320, compact ? 24 : 40, 10),
                        const SizedBox(height: 14),
                        plate(compact ? 110 : 180, 14, 7),
                      ],
                    ),
                  ),
                ],
              ),
              SizedBox(height: d.rowGap + 8),
              plate(150, 18, 9),
              const SizedBox(height: 14),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const NeverScrollableScrollPhysics(),
                child: Row(
                  children: [
                    for (var i = 0; i < 9; i++) ...[
                      plate(d.albumWidth, d.albumWidth),
                      SizedBox(width: d.gap),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A page of one thing: its header first, «Назад» of the title pages.
class MusicPage extends StatelessWidget {
  const MusicPage({super.key, this.header, required this.slivers});

  /// The cover and the words of the page; on a TV they stand still on the
  /// left while the list goes by on the right (docs/design/tv-mode.md 10.7).
  final CoverPageHeader? header;

  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final page = MediaQuery.sizeOf(context);
    // In the hand the cover stands beside «Назад»; on a wide page without
    // the floating bar it begins under it.
    final under =
        d.isTv || d.isCompact(context) || BarBack.maybeOf(context) != null;
    final top =
        d.safeTop(context) +
        (page.height < 480 && d.isPhone ? 0 : 8) +
        (under ? 0 : 56);
    final header = this.header;
    if (d.isTv && header != null) {
      final side = d.pageInsets.left;
      return Scaffold(
        body: DetailPageBody(
          child: _Beside(
            aside: Padding(
              padding: EdgeInsets.fromLTRB(side, top + 8, 0, side * .6),
              child: SizedBox(
                width: math.min(280, page.width * .3),
                child: header._asAside(),
              ),
            ),
            list: CustomScrollView(
              // Not under the cover, nor over it.
              clipBehavior: Clip.hardEdge,
              slivers: [
                SliverToBoxAdapter(child: SizedBox(height: top)),
                for (final s in slivers) FilmWords.sliver(sliver: s),
                SliverToBoxAdapter(
                  child: SizedBox(height: d.bottomOf(context) + 40),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: DetailPageBody(
        child: CustomScrollView(
          clipBehavior: Clip.none,
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: top)),
            if (header != null) SliverToBoxAdapter(child: header),
            // The header carries the cover; the rows come after it landed.
            for (final (i, s) in slivers.indexed)
              i == 0 && header == null ? s : FilmWords.sliver(sliver: s),
            SliverToBoxAdapter(
              child: SizedBox(height: d.bottomOf(context) + 90),
            ),
          ],
        ),
      ),
    );
  }
}

/// The page of a list on a TV: [aside] stands still, [list] goes by beside it.
/// The buttons are at the foot of the left column, so «Down» has nothing
/// under it there and goes to the list, as «Right» does; «Left» comes back
/// (BUG-815). Each column keeps the place the remote had in it.
class _Beside extends StatefulWidget {
  const _Beside({required this.aside, required this.list});

  final Widget aside, list;

  @override
  State<_Beside> createState() => _BesideState();
}

class _BesideState extends State<_Beside> {
  final _aside = _column('music-aside'), _list = _column('music-list');
  final _was = <FocusNode, FocusNode?>{};

  static FocusNode _column(String name) =>
      FocusNode(debugLabel: name, canRequestFocus: false, skipTraversal: true);

  @override
  void dispose() {
    _aside.dispose();
    _list.dispose();
    super.dispose();
  }

  /// From column [from] to the other one. Inside its line an arrow is an
  /// arrow: [TvFocus] says when it ends.
  KeyEventResult _onKey(FocusNode from, KeyEvent e) {
    final on = FocusManager.instance.primaryFocus;
    if (e is KeyUpEvent || on == null) return KeyEventResult.ignored;
    final toList = identical(from, _aside);
    final side = toList ? TraversalDirection.right : TraversalDirection.left;
    final leaves = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => toList,
      LogicalKeyboardKey.arrowRight when toList => TvFocus.endsHere(on, side),
      LogicalKeyboardKey.arrowLeft when !toList => TvFocus.endsHere(on, side),
      _ => false,
    };
    if (!leaves) return KeyEventResult.ignored;
    final to = toList ? _list : _aside;
    final there = to.traversalDescendants;
    final was = _was[to];
    final next = there.contains(was) ? was : there.firstOrNull;
    if (next == null) return KeyEventResult.ignored;
    _was[from] = on;
    next.requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Focus(
        focusNode: _aside,
        onKeyEvent: _onKey,
        child: FocusTraversalGroup(child: widget.aside),
      ),
      Expanded(
        child: Focus(
          focusNode: _list,
          onKeyEvent: _onKey,
          child: FocusTraversalGroup(child: widget.list),
        ),
      ),
    ],
  );
}

/// Horizontal page padding for slivers.
EdgeInsets musicPagePadding(KDensity d, {double top = 0, double bottom = 0}) =>
    EdgeInsets.fromLTRB(d.pageInsets.left, top, d.pageInsets.right, bottom);

/// A section title inside a page.
class MusicSectionTitle extends StatelessWidget {
  const MusicSectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 8),
    child: Semantics(
      container: true,
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    ),
  );
}
