// SPDX-License-Identifier: MPL-2.0
//
// Building blocks of the "Streams" section (TWI-013): avatars with the LIVE
// ring, live and VOD cards with the chapter bar, the attribution line and
// the "Open on Twitch" sheet. No Twitch logo anywhere (brand guidelines,
// research 06 §1.5): Twitch is named in text only.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../l10n/l10n.dart';
import '../../platform/form_factor.dart';
import '../../services/app_services.dart';
import '../../services/external_links.dart';
import '../../shell/glass_nav_bar.dart' show BarBack;
import '../../shell/film_route.dart' show FilmLanding, FilmWords;
import '../../shell/section_active.dart';
import '../../theme/kinolune_theme.dart';
import '../../tv_mode/parts/tv_shade.dart';
import '../../twitch/live_stats.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_service.dart';
import '../../widgets/artwork.dart';
import '../../widgets/cards.dart';
import '../../widgets/focusable.dart';
import '../../widgets/hero_scrim.dart' show textOnHero;
import '../../widgets/qr_code.dart';
import '../../widgets/rolling_count.dart';
import '../../widgets/round_photo.dart';
import '../../widgets/settings_tiles.dart' show copyLink;
import '../../widgets/tv_idle.dart' show TvIdleCaption;
import '../../widgets/k_overlays.dart';
import '../../widgets/k_window.dart';
import '../detail_sections.dart' show heroTitleStyle;
import 'stream_parts.dart';
import 'twitch_live_preview.dart';

export 'stream_parts.dart' show LiveDot, LiveMark, StreamNote;

/// `18.4K` in the UI language.
String compactCount(BuildContext context, int n) => NumberFormat.compact(
  locale: Localizations.localeOf(context).toLanguageTag(),
).format(n);

/// `3 hours ago`, `2 days ago`.
String timeAgo(AppLocalizations l, DateTime now, DateTime t) {
  final d = now.difference(t);
  if (d.inHours < 1) return l.twitchJustNow;
  if (d.inHours < 48) return l.twitchHoursAgo(d.inHours);
  return l.twitchDaysAgo(d.inDays);
}

/// `2:05:00` / `45:10`.
String formatLength(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// A stable colour for a channel without a picture.
Color categoryColor(String gameId) {
  const palette = [
    Color(0xFF7C9CFF),
    Color(0xFF4FC3A1),
    Color(0xFFFFB25B),
    Color(0xFFE86AA6),
    Color(0xFFA48BFF),
    Color(0xFF5BC0EB),
    Color(0xFFC6D65A),
    Color(0xFFFF7F6E),
  ];
  var h = 0;
  for (final c in gameId.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return palette[h % palette.length];
}

/// Round avatar. Who is on air ([live]) has the one red dot; who is not can
/// step back into the dark ([dim], DSN-054). No ring: a line round a thing is
/// the focus.
class TwitchAvatar extends StatelessWidget {
  const TwitchAvatar({
    super.key,
    required this.channel,
    required this.size,
    this.live = false,
    this.dim = false,
  });

  final TwitchChannel channel;
  final double size;
  final bool live;

  /// Off air among others who are on.
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final image = ClipOval(
      child: SizedBox.square(
        dimension: size,
        // The letter stands there while the picture loads and when it does
        // not come.
        child: RoundPhoto(
          url: channel.avatarUrl,
          seed: 'avatar-${channel.login}',
          size: size,
          fallback: ColoredBox(
            color: Color.alphaBlend(
              categoryColor(channel.login).withValues(alpha: .28),
              KColors.bgElevated2,
            ),
            child: ExcludeSemantics(
              child: Center(
                child: Text(
                  channel.displayName.isEmpty
                      ? '?'
                      : channel.displayName.characters.first.toUpperCase(),
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontSize: size * .4,
                    fontWeight: FontWeight.w600,
                    color: KColors.onArt,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final dot = (size * .2).clamp(7.0, 15.0);
    // The dot touches the edge of the circle from inside, in a gap cut out
    // of the picture: whatever holds the picture may cut it round (a focus
    // does) and the dot stays whole.
    final gap = dot * .3;
    final at = liveDotInset(size, dot);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AnimatedOpacity(
            opacity: dim ? .42 : 1,
            duration: PaMotion.of(context).duration(KMotion.crossfadeArt),
            child: live
                ? ClipPath(
                    clipper: _DotCut(
                      Offset(size - at - dot / 2, size - at - dot / 2),
                      dot / 2 + gap,
                    ),
                    child: image,
                  )
                : image,
          ),
          if (live)
            Positioned(
              right: at,
              bottom: at,
              child: LiveDot(size: dot),
            ),
        ],
      ),
    );
  }
}

/// How far from the right and the bottom of a round picture of [size] its
/// [dot] stands: at half past four, inside the circle by half a point.
double liveDotInset(double size, double dot) {
  final r = size / 2;
  return r - (r - dot / 2 - .5) * math.sqrt1_2 - dot / 2;
}

/// Everything but a small circle at [centre].
class _DotCut extends CustomClipper<Path> {
  const _DotCut(this.centre, this.radius);

  final Offset centre;
  final double radius;

  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addOval(Rect.fromCircle(center: centre, radius: radius));

  @override
  bool shouldReclip(_DotCut old) =>
      old.centre != centre || old.radius != radius;
}

/// The signed-in user's own avatar (TWI-032): the Twitch picture from the
/// image cache, else the first letter of the name on a colour.
class TwitchAccountAvatar extends StatelessWidget {
  const TwitchAccountAvatar({
    super.key,
    required this.login,
    required this.name,
    required this.url,
    this.size = 24,
  });

  final String login;
  final String name;
  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final runes = name.trim().runes;
    return RoundPhoto(
      key: const ValueKey('twitch-account-avatar'),
      url: url,
      seed: 'avatar-$login',
      size: size,
      fallback: CircleAvatar(
        backgroundColor: categoryColor(login),
        child: Text(
          runes.isEmpty ? '?' : String.fromCharCode(runes.first).toUpperCase(),
          style: TextStyle(
            fontSize: size * .42,
            fontWeight: FontWeight.w700,
            color: KColors.onArt,
          ),
        ),
      ),
    );
  }
}

/// «LIVE»: the red dot and the word, on a picture or, [bare], among words.
class LiveBadge extends StatelessWidget {
  const LiveBadge({super.key, this.bare = false});

  final bool bare;

  @override
  Widget build(BuildContext context) => LiveMark(word: true, bare: bare);
}

/// Height of a 16:9 card row with two caption lines.
double twitchRowHeight(KDensity d, TextScaler scaler, {double extra = 0}) =>
    d.landscapeWidth * 9 / 16 +
    cardCaptionHeight(d, scaler) +
    (d.isTv ? 12 : 6) +
    extra;

/// The first shelf of the Streams page on a TV with its title and the edge
/// of the screen under it.
double twitchTvShelfHeight(BuildContext context) {
  final d = KDensity.of(context);
  return twitchRowHeight(d, MediaQuery.textScalerOf(context)) +
      // The title over it and the edge a TV may cut.
      72;
}

/// A 16:9 card: artwork with overlays and two caption lines.
class _MediaCard extends StatelessWidget {
  const _MediaCard({
    required this.seed,
    required this.imageUrl,
    required this.title,
    required this.subtitle,
    required this.width,
    required this.onTap,
    this.overlays = const [],
    this.live,
    this.below,
    this.leading,
    this.onCaptionTap,
    this.onContextMenu,
    this.onHighlight,
  });

  final String seed;
  final String? imageUrl;
  final String title;
  final String subtitle;
  final double width;
  final VoidCallback? onTap;
  final List<Widget> overlays;

  /// The channel whose stream plays over the frame in focus (TWI-021).
  final String? live;
  final Widget? below;
  final Widget? leading;

  /// A tap on the caption (the channel line) when it does something else
  /// than [onTap] (TWI-034: open the channel).
  final VoidCallback? onCaptionTap;
  final ValueChanged<Offset>? onContextMenu;
  final ValueChanged<bool>? onHighlight;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KFocusable(
            onActivate: onTap,
            onContextMenu: onContextMenu,
            onHighlightChange: onHighlight,
            lift: true,
            semanticLabel: title,
            builder: (context, focused) => AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TvShade(
                    focused: focused,
                    child: Artwork(
                      url: imageUrl,
                      seed: seed,
                      style: ArtStyle.backdrop,
                    ),
                  ),
                  if (live case final login?)
                    TwitchLivePreview(login: login, focused: focused),
                  ...overlays,
                ],
              ),
            ),
          ),
          ?below,
          SizedBox(height: d.isTv ? 8 : 6),
          TvIdleCaption(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onCaptionTap ?? onTap,
              // As on the picture: a long press opens the menu, not the card.
              onLongPressStart: onContextMenu == null
                  ? null
                  : (e) => onContextMenu!(e.globalPosition),
              onSecondaryTapUp: onContextMenu == null
                  ? null
                  : (e) => onContextMenu!(e.globalPosition),
              // The card above is the button for screen readers (UI-021).
              excludeFromSemantics: true,
              child: Row(
                children: [
                  if (leading != null) ...[leading!, const SizedBox(width: 8)],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ExcludeSemantics(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A live stream: preview frame, LIVE, viewers, avatar, name, category.
class TwitchLiveCard extends StatelessWidget {
  const TwitchLiveCard({
    super.key,
    required this.stream,
    required this.channel,
    required this.width,
    this.onTap,
    this.onChannel,
    this.onContextMenu,
    this.showGame = true,
    this.language,
    this.onHighlight,
  });

  /// The card is looked at (the pointer, the remote), or no longer: its
  /// frame lights the page (DSN-054).
  final ValueChanged<bool>? onHighlight;

  final TwitchStream stream;
  final TwitchChannel channel;
  final double width;
  final VoidCallback? onTap;

  /// A tap on the channel line opens the channel (TWI-034).
  final VoidCallback? onChannel;
  final ValueChanged<Offset>? onContextMenu;

  /// The category in the caption (off on a category page).
  final bool showGame;

  /// The broadcast language (ISO 639-1) in the caption, by its own name.
  final String? language;

  /// [code] by its own name; null for none or "other".
  static String? languageLabel(String? code) =>
      code == null || code.isEmpty || code == 'other'
      ? null
      : twitchLanguageName(code);

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final game = showGame ? stream.gameName : null;
    final lang = languageLabel(language);
    return _MediaCard(
      seed: 'live-${stream.login}',
      imageUrl: stream.preview(640, 360),
      live: stream.login,
      title: stream.displayName,
      subtitle: [stream.title, ?game, ?lang].join(' · '),
      width: width,
      onTap: onTap,
      onCaptionTap: onChannel,
      onContextMenu: onContextMenu,
      leading: TwitchAvatar(channel: channel, size: d.isTv ? 30 : 32),
      onHighlight: onHighlight,
      overlays: [
        // On air and by how many watched: one mark says both.
        Positioned(
          left: 8,
          bottom: 8,
          child: LiveMark(
            viewers: LiveViewerCount(
              key: ValueKey('twitch-live-viewers-${stream.login}'),
              stream: stream,
              compact: true,
              icon: false,
            ),
          ),
        ),
      ],
    );
  }
}

/// The eye before a live viewer count (TWI-044).
const liveViewersIcon = Icons.visibility_rounded;

final _sharedLiveStats = Expando<LiveStats>('liveStats');

/// The app's one [LiveStats] poll (TWI-044): a [LiveStatsScope] above, or
/// one per [TwitchService]; null without app services (bare widget tests).
LiveStats? liveStatsOf(BuildContext context) {
  final scope = LiveStatsScope.maybeOf(context);
  if (scope != null) return scope;
  final services = context.getInheritedWidgetOfExactType<Services>()?.notifier;
  if (services == null) return null;
  final TwitchService twitch = services.twitch;
  return _sharedLiveStats[twitch] ??= LiveStats(
    backend: twitch.backend,
    clock: services.clock,
    observeLifecycle: true,
  );
}

/// An eye and the live viewer count of a channel, kept current by the
/// shared [LiveStats] poll while on screen; the digits roll to each new
/// number ([RollingCount]). [stream]: what the screen already knows (shown
/// at once); otherwise [userId] or [login] are asked for. Shows nothing
/// while the count is unknown or the channel is offline.
class LiveViewerCount extends StatefulWidget {
  const LiveViewerCount({
    super.key,
    this.stream,
    this.userId,
    this.login,
    this.compact = false,
    this.style,
    this.iconSize,
    this.color,
    this.icon = true,
  }) : assert(stream != null || userId != null || login != null);

  final TwitchStream? stream;
  final String? userId;
  final String? login;

  /// `12,3 тыс.` (cards) instead of `12 345` (pages, players).
  final bool compact;
  final TextStyle? style;
  final double? iconSize;

  /// The eye before the number; off where the red dot stands before it.
  final bool icon;

  /// Icon and text colour; the ambient text colour by default.
  final Color? color;

  @override
  State<LiveViewerCount> createState() => _LiveViewerCountState();
}

class _LiveViewerCountState extends State<LiveViewerCount> {
  LiveStats? _stats;
  LiveStatsSubscription? _sub;

  /// Off while the widget is not on screen: a page under another one
  /// (tickers are muted there) ...
  ValueListenable<TickerModeData>? _onScreen;

  /// ... or a hidden section of the shell's `IndexedStack` (it keeps
  /// tickers running, so the shell says it).
  bool _sectionActive = true;

  String? get _userId {
    final id = widget.stream?.userId ?? widget.userId;
    return id == null || id.isEmpty ? null : id;
  }

  String? get _login => widget.stream?.login ?? widget.login;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onScreen = TickerMode.getValuesNotifier(context);
    final stats = liveStatsOf(context);
    final active = SectionActive.of(context);
    var changed = !identical(stats, _stats) || active != _sectionActive;
    if (!identical(onScreen, _onScreen)) {
      _onScreen?.removeListener(_onScreenChanged);
      _onScreen = onScreen..addListener(_onScreenChanged);
      changed = true;
    }
    _stats = stats;
    _sectionActive = active;
    if (changed || _sub == null) _subscribe();
  }

  @override
  void didUpdateWidget(LiveViewerCount old) {
    super.didUpdateWidget(old);
    final oldId = old.stream?.userId ?? old.userId;
    final oldLogin = old.stream?.login ?? old.login;
    if (oldId != _userId || oldLogin != _login) {
      _subscribe();
    } else if (widget.stream case final s? when !identical(s, old.stream)) {
      // A newer listing of the screen: newer than the poll, it wins.
      _sub?.offer(s);
    }
  }

  void _onScreenChanged() {
    if (!mounted) return;
    _subscribe();
    // The ticker mode flips while the tree rebuilds: redraw after it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  void _subscribe() {
    _sub?.cancel();
    _sub = null;
    final stats = _stats;
    final id = _userId, login = _login;
    final shown = _sectionActive && (_onScreen?.value.enabled ?? true);
    if (stats != null &&
        shown &&
        (id != null || (login != null && login.isNotEmpty))) {
      _sub = stats.subscribe(userId: id, login: login, seed: widget.stream);
    }
  }

  @override
  void dispose() {
    _onScreen?.removeListener(_onScreenChanged);
    _sub?.cancel();
    super.dispose();
  }

  Widget _count(BuildContext context, int? viewers) {
    if (viewers == null) return const SizedBox.shrink();
    final l = context.l10n;
    final base = DefaultTextStyle.of(context).style.merge(widget.style);
    final style = widget.color == null
        ? base
        : base.copyWith(color: widget.color);
    final size = widget.iconSize ?? (style.fontSize ?? 14) * 1.05;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.icon) ...[
          ExcludeSemantics(
            child: Icon(liveViewersIcon, size: size, color: style.color),
          ),
          SizedBox(width: size * .3),
        ],
        RollingCount(
          value: viewers,
          compact: widget.compact,
          style: style,
          semanticsLabel: (shown) => l.twitchViewersCount(viewers, shown),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final entry = _sub?.entry;
    if (entry == null) return _count(context, widget.stream?.viewers);
    return ValueListenableBuilder<TwitchStream?>(
      valueListenable: entry,
      builder: (context, s, _) => _count(
        context,
        s?.viewers ?? (entry.offline ? null : widget.stream?.viewers),
      ),
    );
  }
}

/// How bright each game of [chapters] is drawn, by its id: tones of one
/// light, the longest game the brightest (DSN-054). A colour per game said
/// nothing and shouted beside the picture; the cover is the key.
Map<String, double> chapterTones(
  List<TwitchChapter> chapters,
  Duration duration,
) {
  final length = <String, int>{};
  for (final c in chapters) {
    length.update(
      c.gameId,
      (v) => v + ((c.end ?? duration) - c.start).inMilliseconds,
      ifAbsent: () => ((c.end ?? duration) - c.start).inMilliseconds,
    );
  }
  final byLength = length.keys.toList()
    ..sort((a, b) => length[b]!.compareTo(length[a]!));
  const tones = [.92, .5, .3, .7, .4];
  return {for (final (i, id) in byLength.indexed) id: tones[i % tones.length]};
}

/// Band of the categories along a VOD (TWI-008 chapters); an approximate
/// chapter is drawn faded.
class ChapterBar extends StatelessWidget {
  const ChapterBar({
    super.key,
    required this.chapters,
    required this.duration,
    this.height = 3,
  });

  final List<TwitchChapter> chapters;
  final Duration duration;
  final double height;

  @override
  Widget build(BuildContext context) {
    final total = duration.inMilliseconds;
    if (chapters.isEmpty || total <= 0) return SizedBox(height: height);
    final names = {for (final c in chapters) ?c.gameName}.join(' · ');
    final tones = chapterTones(chapters, duration);
    return Semantics(
      label: names,
      child: SizedBox(
        height: height,
        child: Row(
          spacing: 2,
          children: [
            for (final c in chapters)
              Expanded(
                flex:
                    (((c.end ?? duration) - c.start).inMilliseconds *
                            1000 ~/
                            total)
                        .clamp(1, 1000),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: KColors.overlay(
                      tones[c.gameId]! * (c.approximate ? .45 : 1),
                    ),
                    borderRadius: BorderRadius.circular(height),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The chapters of a VOD on the player's timeline (TWI-027): one segment
/// per chapter, as long as the chapter, with the game's cover and name when
/// they fit; the playing one is bright. Tapping a segment seeks to its
/// start. Not focusable: on a TV ↑/↓ jump between chapters instead.
class TwitchChapterStrip extends StatelessWidget {
  const TwitchChapterStrip({
    super.key,
    required this.chapters,
    required this.duration,
    required this.position,
    required this.onSeek,
    this.height = 30,
  });

  final List<TwitchChapter> chapters;
  final Duration duration;
  final Duration position;
  final ValueChanged<Duration> onSeek;
  final double height;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final total = duration.inMilliseconds;
    if (chapters.length < 2 || total <= 0) return const SizedBox.shrink();
    final sorted = [...chapters]..sort((a, b) => a.start.compareTo(b.start));
    var current = 0;
    for (final (i, c) in sorted.indexed) {
      if (c.start <= position) current = i;
    }
    return SizedBox(
      key: const ValueKey('twitch-chapter-strip'),
      height: height,
      child: Row(
        children: [
          for (final (i, c) in sorted.indexed)
            Expanded(
              flex:
                  (((i + 1 < sorted.length ? sorted[i + 1].start : duration) -
                                  c.start)
                              .inMilliseconds *
                          1000 ~/
                          total)
                      .clamp(1, 1000),
              child: Padding(
                padding: EdgeInsets.only(left: i == 0 ? 0 : 2),
                child: _ChapterSegment(
                  key: ValueKey('twitch-chapter-seg-$i'),
                  chapter: c,
                  current: i == current,
                  height: height,
                  label: l.twitchChapterAt(
                    c.gameName ?? l.twitchPlayerVod,
                    formatLength(c.start),
                  ),
                  onTap: () => onSeek(c.start),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ChapterSegment extends StatelessWidget {
  const _ChapterSegment({
    super.key,
    required this.chapter,
    required this.current,
    required this.height,
    required this.label,
    required this.onTap,
  });

  final TwitchChapter chapter;
  final bool current;
  final double height;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final name = chapter.gameName ?? '';
    final art = twitchImage(
      chapter.boxArtUrl ?? twitchBoxArtTemplate(chapter.gameId),
      52,
      72,
    );
    final iconW = height * .66;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              // The one that plays is a lighter place of the same strip.
              color: KColors.onArt.withValues(alpha: current ? .3 : .13),
              borderRadius: BorderRadius.circular(height * .3),
            ),
            child: LayoutBuilder(
              builder: (context, c) {
                final showIcon = c.maxWidth >= iconW + 8;
                final showName = c.maxWidth >= iconW + 56 && name.isNotEmpty;
                if (!showIcon) return const SizedBox.expand();
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: SizedBox(
                          width: iconW,
                          height: height - 6,
                          child: art == null
                              ? ColoredBox(
                                  color: KColors.sunken.withValues(alpha: .35),
                                  child: Center(
                                    child: Text(
                                      name.isEmpty
                                          ? '?'
                                          : name.characters.first.toUpperCase(),
                                      style: const TextStyle(
                                        color: KColors.onArt,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                )
                              : Artwork(
                                  url: art,
                                  seed: 'game-${chapter.gameId}',
                                  style: ArtStyle.poster,
                                ),
                        ),
                      ),
                      if (showName) ...[
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: KColors.onArt.withValues(
                                alpha: current ? 1 : .82,
                              ),
                              fontSize: height * .43,
                              fontWeight: current
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              shadows: const [
                                Shadow(blurRadius: 6),
                                Shadow(blurRadius: 2),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// A VOD: thumbnail, length, "deleted in N days", lock for sub-only,
/// progress and the chapter bar.
class TwitchVodCard extends StatelessWidget {
  const TwitchVodCard({
    super.key,
    required this.video,
    required this.width,
    required this.now,
    this.onTap,
    this.showChannel = true,
  });

  final TwitchVideo video;
  final double width;
  final DateTime now;
  final VoidCallback? onTap;
  final bool showChannel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final days = video.daysLeft(now);
    final progress = video.progress?.fraction;
    final chapter = video.chapters.isEmpty
        ? null
        : video.chapters.first.approximate
        ? '≈ ${video.chapters.first.gameName ?? ''}'
        : video.chapters.map((c) => c.gameName).nonNulls.toSet().join(', ');
    final title = video.title.isEmpty ? video.displayName : video.title;
    return _MediaCard(
      seed: 'vod-${video.id}',
      imageUrl: twitchImage(video.thumbnailUrl, 640, 360),
      title: title,
      subtitle: [
        if (showChannel && video.displayName.isNotEmpty) video.displayName,
        timeAgo(l, now, video.publishedAt),
        ?chapter,
      ].join(' · '),
      width: width,
      onTap: onTap,
      below: video.chapters.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 4),
              child: ChapterBar(
                chapters: video.chapters,
                duration: video.duration,
              ),
            ),
      overlays: [
        if (video.subOnly) ...[
          ColoredBox(color: KColors.sunken.withValues(alpha: .45)),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, color: KColors.onArt, size: 26),
                const SizedBox(height: 4),
                ArtMark(child: Text(l.twitchSubOnly)),
              ],
            ),
          ),
        ],
        if (days != null && days <= 7)
          Positioned(
            left: 8,
            top: 8,
            child: ArtMark(
              urgent: days <= 2,
              child: Text(l.twitchExpiresIn(days)),
            ),
          ),
        Positioned(
          right: 8,
          bottom: progress == null ? 8 : 16,
          child: ArtMark(child: Text(formatLength(video.duration))),
        ),
        if (progress != null)
          Positioned(
            left: 8,
            right: 8,
            bottom: 7,
            child: KProgressBar(value: progress),
          ),
      ],
    );
  }
}

/// A clip card.
class TwitchClipCard extends StatelessWidget {
  const TwitchClipCard({
    super.key,
    required this.clip,
    required this.width,
    this.onTap,
  });

  final TwitchClip clip;
  final double width;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final creator = clip.creatorName;
    return _MediaCard(
      seed: 'clip-${clip.slug}',
      imageUrl: clip.thumbnailUrl,
      title: clip.title,
      subtitle: [
        compactCount(context, clip.viewCount),
        if (creator != null) context.l10n.twitchClipBy(creator),
      ].join(' · '),
      width: width,
      onTap: onTap,
      overlays: [
        Positioned(
          right: 8,
          bottom: 8,
          child: ArtMark(child: Text(formatLength(clip.duration))),
        ),
      ],
    );
  }
}

/// The attribution line: data and video come from Twitch; we are not
/// Twitch (research 06 §1.5). Text only, no logo.
class TwitchAttribution extends StatelessWidget {
  const TwitchAttribution({super.key});

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      key: const ValueKey('twitch-attribution'),
      padding: EdgeInsets.fromLTRB(d.pageInsets.left, 8, d.pageInsets.right, 8),
      child: Text(
        context.l10n.twitchAttribution,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: KColors.textTertiary),
      ),
    );
  }
}

/// "Open on Twitch": the link as a QR code (scan with the phone that has
/// the Twitch app; the https link opens it) and as text to copy, on every
/// device, TVs included. Phones and desktops also get "Open", which hands
/// the link to the Twitch app or the browser (`url_launcher`, TWI-005).
Future<void> showOpenOnTwitch(
  BuildContext context,
  String url, {
  String? message,
}) {
  final l = context.l10n;
  return showKDialog<void>(
    context: context,
    builder: (context) {
      // A TV has nothing to open the link with: QR code and copy only.
      final tv = FormFactorScope.of(context) == FormFactor.tv;
      return KWindow(
        key: const ValueKey('twitch-open-dialog'),
        title: l.twitchOpenOnTwitch,
        message: message,
        actions: [
          KButton(
            label: l.twitchCopyLink,
            onPressed: () => copyLink(context, url),
          ),
          KButton(
            autofocus: tv,
            label: l.twitchClose,
            onPressed: () => Navigator.of(context).pop(),
          ),
          if (!tv)
            KButton(
              key: const ValueKey('twitch-open-link'),
              autofocus: true,
              primary: true,
              label: l.twitchOpenLink,
              onPressed: () async {
                final navigator = Navigator.of(context);
                if (await openExternalLink(Uri.parse(url))) navigator.pop();
              },
            ),
        ],
        child: LinkCode(url: url, hint: l.twitchOpenOnTwitchHint),
      );
    },
  );
}

/// A link to be opened by another device: its QR code and its text.
class LinkCode extends StatelessWidget {
  const LinkCode({
    super.key,
    required this.url,
    this.hint,
    this.name,
    this.size = 176,
  });

  final String url;

  /// What to do with the code.
  final String? hint;

  /// Where it leads (the site), over the address.
  final Widget? name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final quiet = theme.bodySmall?.copyWith(color: KColors.textSecondary);
    return Column(
      children: [
        QrCodeView(data: url, size: size),
        const SizedBox(height: 14),
        ?name,
        SelectableText(url, textAlign: TextAlign.center, style: quiet),
        if (hint case final h?) ...[
          const SizedBox(height: 4),
          Text(h, textAlign: TextAlign.center, style: quiet),
        ],
      ],
    );
  }
}

/// A row title with page insets, for rows that are not [MediaRow]s.
class TwitchRowTitle extends StatelessWidget {
  const TwitchRowTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: d.pageInsets.left,
        right: d.pageInsets.right,
        bottom: 10,
      ),
      child: Semantics(
        container: true,
        header: true,
        child: Text(
          text,
          style: Theme.of(context).textTheme.titleLarge,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}

/// Who is on air and what: the picture and the name, the title of the stream
/// as the large line, and under it the live mark with the viewers, the
/// category and how long it runs. Over the frame of the stream.
class StreamWords extends StatelessWidget {
  const StreamWords({
    super.key,
    required this.channel,
    required this.stream,
    this.page = false,
  });

  final TwitchChannel channel;
  final TwitchStream stream;

  /// The page of the channel itself: its name is the large line, the title
  /// of the stream stands under it.
  final bool page;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final now = Services.of(context).clock();
    final started = stream.startedAt;
    final quiet = (d.isPhone ? theme.bodySmall : theme.bodyMedium)?.copyWith(
      color: textOnHero,
    );
    final centred = page && d.isCompact(context);
    final facts = Wrap(
      spacing: 12,
      runSpacing: 4,
      alignment: centred ? WrapAlignment.center : WrapAlignment.start,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        LiveMark(
          word: true,
          bare: true,
          viewers: LiveViewerCount(
            key: ValueKey('twitch-lead-viewers-${stream.login}'),
            stream: stream,
            compact: !page,
          ),
        ),
        if (stream.gameName case final g? when g.isNotEmpty)
          Text(g, style: quiet),
        if (started != null && now.isAfter(started))
          Text(
            l.twitchChannelOnAirFor(formatLength(now.difference(started))),
            style: quiet,
          ),
      ],
    );
    if (page) {
      return ChannelWords(channel: channel, title: stream.title, line: facts);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TwitchAvatar(channel: channel, size: d.isTv ? 34 : 36),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                channel.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.titleMedium,
              ),
            ),
          ],
        ),
        SizedBox(height: d.isTv ? 8 : 10),
        // Large already: it grows with the text of the system only a part of
        // the way, so that two lines of it stay whole.
        MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: Text(
            stream.title.isEmpty ? channel.displayName : stream.title,
            maxLines: d.isTv ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: heroTitleStyle(
              context,
              scale: d.isTv ? .6 : (d.isPhone ? .7 : .8),
            ),
          ),
        ),
        SizedBox(height: d.isTv ? 8 : 10),
        facts,
      ],
    );
  }
}

/// The words of a channel's page: its picture and its name as the large
/// line, the title of the stream and a line of facts. In the middle on a
/// phone.
class ChannelWords extends StatelessWidget {
  const ChannelWords({
    super.key,
    required this.channel,
    required this.line,
    this.title = '',
  });

  final TwitchChannel channel;
  final String title;
  final Widget line;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final centred = d.isCompact(context);
    final align = centred ? TextAlign.center : TextAlign.start;
    // A name is one word: it becomes smaller rather than break.
    final name = Semantics(
      header: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: centred ? Alignment.center : Alignment.centerLeft,
        child: Text(
          channel.displayName,
          maxLines: 1,
          style: heroTitleStyle(context),
        ),
      ),
    );
    final size = d.isTv ? 60.0 : (centred ? 72.0 : 76.0);
    // The picture that was touched to come here lands in this place, the
    // words come after it.
    final avatar = FilmLanding(
      radius: size / 2,
      child: TwitchAvatar(channel: channel, size: size),
    );
    return Column(
      key: const ValueKey('twitch-channel-status'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        if (centred) ...[
          avatar,
          const SizedBox(height: 10),
          FilmWords(child: name),
        ] else
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              avatar,
              SizedBox(width: d.isTv ? 16 : 20),
              Flexible(child: FilmWords(child: name)),
            ],
          ),
        SizedBox(height: d.isTv ? 8 : 10),
        if (title.isNotEmpty) ...[
          FilmWords(
            child: Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: align,
              style: theme.titleMedium,
            ),
          ),
          const SizedBox(height: 6),
        ],
        FilmWords(child: line),
      ],
    );
  }
}

/// The head of a page about a game: its cover, what this is, the name as the
/// large line and what can be done.
class CoverHead extends StatelessWidget {
  const CoverHead({
    super.key,
    required this.cover,
    required this.seed,
    required this.kind,
    required this.name,
    this.facts,
    this.action,
    this.more,
  });

  final String? cover;
  final String seed;
  final String kind;
  final String name;
  final String? facts;

  /// The main action, under the words.
  final Widget? action;

  /// «•••» at the end.
  final Widget? more;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final compact = d.isCompact(context);
    final width = d.isTv ? 104.0 : (compact ? 104.0 : 148.0);
    final quiet = theme.bodyMedium?.copyWith(color: textOnHero);
    final picture = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(d.cardRadius),
        boxShadow: [
          BoxShadow(
            color: KColors.sunken.withValues(alpha: .4),
            blurRadius: 30,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(d.cardRadius),
        child: SizedBox(
          width: width,
          height: width * 4 / 3,
          child: ExcludeSemantics(
            child: Artwork(url: cover, seed: seed, style: ArtStyle.poster),
          ),
        ),
      ),
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(kind, style: quiet),
        const SizedBox(height: 4),
        Semantics(
          header: true,
          child: Text(
            name,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: heroTitleStyle(context, scale: compact ? .72 : .78),
          ),
        ),
        if (facts case final f? when f.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(f, style: quiet),
        ],
        if (!compact)
          if (action case final a?) ...[const SizedBox(height: 18), a],
      ],
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        d.safeTop(context) +
            (d.isTv || BarBack.maybeOf(context) != null ? 8 : 64),
        d.pageInsets.right,
        d.isTv ? 18 : 26,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // The cover that was touched lands here.
              FilmLanding(radius: d.cardRadius, child: picture),
              SizedBox(width: compact ? 16 : 26),
              Expanded(child: FilmWords(child: words)),
              if (more case final m?) ...[const SizedBox(width: 12), m],
            ],
          ),
          if (compact)
            if (action case final a?) ...[const SizedBox(height: 20), a],
        ],
      ),
    );
  }
}
