// SPDX-License-Identifier: MPL-2.0
//
// «Новое в медиатеке» as a banner (DSN-032, owner notes 2026-12-09 №1): the
// notice of new titles after a scan shows each title on glass like a small
// Apple TV banner — the backdrop edge to edge with the title and the
// ratings on it (TMDB, IMDb, Shikimori, AniList — what the library has),
// what is new (a movie, an episode, three episodes) with the number of
// seasons and episodes, two lines of the overview. Several titles are pages:
// they turn by themselves every few seconds (not under Reduce Motion, not
// while the pointer or the focus is anywhere on the card, and never again
// once the user turned a page himself), by a swipe, by the
// arrows over the art or by Left/Right of the remote on the focused page.
// A tap, a click or OK opens the title's page. The card around it (buttons,
// focus, auto-hide) is notice_host.dart; the pages come from
// notice_feeds.dart.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/detail_sections.dart' show ratingSourceLabel;
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/local_pictures.dart';
import 'in_app_notices.dart';

/// At most this many titles in one banner.
const maxNoticeMedia = 10;

/// How long a page stays before the next one; every page after the first
/// keeps the card this much longer.
const noticeMediaPage = Duration(seconds: 5);

/// The pages of the titles of a library notice; [onPage] reports the page
/// shown, [onOpen] opens a title.
class NoticeMediaBanner extends StatefulWidget {
  const NoticeMediaBanner({
    super.key,
    required this.media,
    required this.compact,
    required this.tv,
    required this.onOpen,
    this.onPage,
    this.onFocus,
    this.pageFocus,
    this.paused = false,
    this.shownId,
  });

  /// The title to open at (the capsule was showing it); null: the first.
  final String? shownId;

  final List<NoticeMedia> media;
  final bool compact;
  final bool tv;
  final ValueChanged<NoticeMedia> onOpen;
  final ValueChanged<int>? onPage;

  /// The remote is on the page: the card round it shows that, a frame of
  /// its own would cross the glass (DSN-054).
  final ValueChanged<bool>? onFocus;

  /// Focus of the page: the remote lands here when it enters the card.
  final FocusNode? pageFocus;

  /// The card is held (the focus or the pointer is on it, its buttons
  /// included): the pages stay put, so «Open» opens the title shown.
  final bool paused;

  @override
  State<NoticeMediaBanner> createState() => NoticeMediaBannerState();
}

class NoticeMediaBannerState extends State<NoticeMediaBanner> {
  int _index = 0;

  /// +1 when the last turn went forward, for the slide of the pages.
  int _direction = 1;
  Timer? _auto;
  bool _hovered = false;
  bool _focused = false;

  /// The user turned a page himself: no more turning by itself.
  bool _stopped = false;

  /// The page shown.
  int get index => _index;

  int get _count => widget.media.length;

  @override
  void initState() {
    super.initState();
    final at = widget.media.indexWhere((m) => m.item.id == widget.shownId);
    if (at > 0) _index = at;
    WidgetsBinding.instance.addPostFrameCallback((_) => _schedule());
  }

  @override
  void didUpdateWidget(NoticeMediaBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The feed posts the batch again with ratings, or with more titles
    // (re-sorted, newest first): the title shown stays shown.
    final old = oldWidget.media;
    if (_index < old.length) {
      final id = old[_index].item.id;
      final at = widget.media.indexWhere((m) => m.item.id == id);
      if (at >= 0) _index = at;
    }
    if (_index >= _count) _index = _count - 1;
    if (_index < 0) _index = 0;
    _schedule();
  }

  @override
  void dispose() {
    _auto?.cancel();
    super.dispose();
  }

  bool get _reduce => PaMotion.of(context).reduceMotion;

  /// Turns the pages by themselves unless someone looks at one.
  void _schedule() {
    _auto?.cancel();
    _auto = null;
    if (!mounted ||
        _count < 2 ||
        _hovered ||
        _focused ||
        _stopped ||
        widget.paused ||
        _reduce) {
      return;
    }
    _auto = Timer(noticeMediaPage, () => _go(_index + 1, wrap: true));
  }

  void _go(int to, {bool wrap = false}) {
    if (!mounted || _count < 2) return;
    var next = to;
    if (wrap) {
      next = to % _count;
    } else if (to < 0 || to >= _count) {
      return;
    }
    if (next == _index) return;
    setState(() {
      _direction = next > _index || (wrap && next == 0 && to >= _count)
          ? 1
          : -1;
      _index = next;
    });
    widget.onPage?.call(next);
    _schedule();
  }

  /// A page turned by the user (arrow, swipe, remote) stops the auto-turn.
  void next() {
    _stopped = true;
    _go(_index + 1);
  }

  void previous() {
    _stopped = true;
    _go(_index - 1);
  }

  void _setHovered(bool v) {
    if (_hovered == v) return;
    _hovered = v;
    _schedule();
  }

  void _setFocused(bool v) {
    if (_focused == v) return;
    _focused = v;
    widget.onFocus?.call(v);
    _schedule();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight) {
      next();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft) {
      previous();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onSwipe(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    if (v < -200) next();
    if (v > 200) previous();
  }

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    final m = widget.media[_index];
    // Keyed by the title, not the position: a re-sorted batch does not
    // play a page turn for the same title.
    final pageKey = ValueKey('notice-media-page-${m.item.id}');
    final page = KeyedSubtree(
      key: pageKey,
      child: _MediaPage(
        media: m,
        index: _index,
        count: _count,
        compact: widget.compact,
        tv: widget.tv,
        onPrevious: _index > 0 ? previous : null,
        onNext: _index < _count - 1 ? next : null,
      ),
    );
    final switcher = AnimatedSwitcher(
      duration: motion.normal,
      switchInCurve: motion.decelerate,
      switchOutCurve: motion.accelerate,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topCenter,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) {
        final incoming = child.key == pageKey;
        final dx = (incoming ? .12 : -.12) * _direction;
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: Offset(dx, 0),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      child: page,
    );
    final l = context.l10n;
    final focusable = KFocusable(
      key: const ValueKey('notice-media-page'),
      focusNode: widget.pageFocus,
      onActivate: m.onOpen == null ? null : () => widget.onOpen(m),
      onFocusChange: _setFocused,
      focusScale: 1,
      light: false,
      shadow: false,
      frame: false,
      haptic: null,
      radius: 0,
      semanticLabel: [
        m.item.title,
        if (_count > 1) l.noticeMediaPosition(_index + 1, _count),
      ].join(', '),
      builder: (context, _) => PaAnimatedSize(
        duration: motion.normal,
        curve: motion.standard,
        alignment: Alignment.topCenter,
        child: ClipRect(child: switcher),
      ),
    );
    return MouseRegion(
      key: const ValueKey('notice-media'),
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: GestureDetector(
          onHorizontalDragEnd: _count > 1 ? _onSwipe : null,
          child: focusable,
        ),
      ),
    );
  }
}

/// The dots under a banner of several titles.
class NoticeMediaDots extends StatelessWidget {
  const NoticeMediaDots({super.key, required this.index, required this.count});

  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    return ExcludeSemantics(
      child: Row(
        key: const ValueKey('notice-media-dots'),
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: motion.fast,
              curve: motion.standard,
              margin: const EdgeInsets.symmetric(horizontal: 2.5),
              width: i == index ? 16 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: i == index ? KColors.textPrimary : KColors.overlay(.28),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
    );
  }
}

class _MediaPage extends StatelessWidget {
  const _MediaPage({
    required this.media,
    required this.index,
    required this.count,
    required this.compact,
    required this.tv,
    this.onPrevious,
    this.onNext,
  });

  final NoticeMedia media;
  final int index;
  final int count;
  final bool compact;
  final bool tv;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  /// What is new: a movie, an episode, N episodes; with the seasons and
  /// episodes of a show once they are read.
  String _whatsNew(AppLocalizations l) {
    final item = media.item;
    final eps = media.episodes;
    final parts = <String>[
      if (item.year case final y?) '$y',
      if (eps.isEmpty)
        l.noticeNewMovie
      else if (eps.length == 1)
        l.noticeNewEpisode('${episodeCode(l, eps.single)} ${eps.single.title}')
      else
        l.noticeNewEpisodes(eps.length),
    ];
    return parts.join(' · ');
  }

  String? _counts(AppLocalizations l) {
    final parts = [
      if (media.seasonCount case final s?) l.showSeasonCount(s),
      if (media.episodeCount case final e?) l.showEpisodeCount(e),
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final item = media.item;
    final artHeight = compact ? 108.0 : (tv ? 136.0 : 140.0);
    final pad = tv ? 18.0 : 14.0;
    final overview = item.overview?.trim();
    final counts = _counts(l);
    // The art is at least [artHeight] and grows with a long title and a
    // second line of ratings, so the title never runs over the labels.
    final labelSpace = tv ? 42.0 : 38.0;
    // The arrows sit together on the right of the art: the title keeps
    // clear of them and on one line with the text below (DSN-045).
    final arrows = count > 1 && !tv;
    final right = !arrows
        ? pad
        : (onPrevious != null && onNext != null ? 84.0 : 44.0);
    final art = Stack(
      key: const ValueKey('notice-media-art'),
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          // The art melts into the glass at the bottom (no hard edge), a
          // scrim keeps the title on it readable.
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0, .62, 1],
              colors: [
                KColors.onArt,
                KColors.onArt,
                KColors.onArt.withValues(alpha: 0),
              ],
            ).createShader(r),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Artwork(
                  url: item.backdropUrl ?? posterOf(context, item),
                  seed: item.id,
                  style: ArtStyle.backdrop,
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0, .4, 1],
                      colors: [
                        KColors.sunken.withValues(alpha: .3),
                        KColors.sunken.withValues(alpha: 0),
                        KColors.sunken.withValues(alpha: .7),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: artHeight),
          child: Align(
            alignment: Alignment.bottomLeft,
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, labelSpace, right, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.title,
                    key: const ValueKey('notice-media-title'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: KColors.onArt,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                      shadows: [
                        Shadow(
                          color: KColors.sunken.withValues(alpha: .6),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                  ),
                  if (media.ratings.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    _Ratings(ratings: media.ratings),
                  ],
                ],
              ),
            ),
          ),
        ),
        Positioned(
          top: 10,
          left: 10,
          child: _Label(
            key: const ValueKey('notice-media-label'),
            text: l.noticeNewInLibrary,
            tv: tv,
          ),
        ),
        if (count > 1)
          Positioned(
            top: 10,
            right: 10,
            child: _Label(
              key: const ValueKey('notice-media-position'),
              text: l.noticeMediaPosition(index + 1, count),
              tv: tv,
            ),
          ),
        if (count > 1 && !tv) ...[
          if (onPrevious != null)
            Positioned(
              right: onNext == null ? 0 : 40,
              top: 0,
              bottom: 0,
              child: Center(
                child: _Arrow(
                  key: const ValueKey('notice-media-previous'),
                  icon: Icons.chevron_left_rounded,
                  tooltip: l.noticeMediaPrevious,
                  onTap: onPrevious!,
                ),
              ),
            ),
          if (onNext != null)
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: Center(
                child: _Arrow(
                  key: const ValueKey('notice-media-next'),
                  icon: Icons.chevron_right_rounded,
                  tooltip: l.noticeMediaNext,
                  onTap: onNext!,
                ),
              ),
            ),
        ],
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        art,
        Padding(
          padding: EdgeInsets.fromLTRB(pad, 10, pad, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _whatsNew(l),
                key: const ValueKey('notice-media-new'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: KColors.accentSoft,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (counts != null) ...[
                const SizedBox(height: 2),
                Text(
                  counts,
                  key: const ValueKey('notice-media-counts'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: KColors.textSecondary,
                  ),
                ),
              ],
              if (overview != null && overview.isNotEmpty) ...[
                SizedBox(height: d.isTv ? 8 : 6),
                Text(
                  overview,
                  key: const ValueKey('notice-media-overview'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: KColors.textSecondary,
                    height: 1.3,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// `★ TMDB 7.8   ★ IMDb 8.0` on the art.
class _Ratings extends StatelessWidget {
  const _Ratings({required this.ratings});

  final List<ExternalRating> ratings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    final f = NumberFormat('0.0', locale);
    final style = theme.textTheme.labelMedium?.copyWith(
      color: KColors.onArt,
      fontWeight: FontWeight.w600,
    );
    return Wrap(
      key: const ValueKey('notice-media-ratings'),
      spacing: 12,
      runSpacing: 4,
      children: [
        for (final r in ratings.take(4))
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.star_rounded, size: 15, color: KColors.statusWarning),
              const SizedBox(width: 3),
              Text(
                '${ratingSourceLabel(r.source)} ${f.format(r.value)}',
                style: style,
              ),
            ],
          ),
      ],
    );
  }
}

/// A small tinted chip on the art: no BackdropFilter of its own (the card is
/// glass already and the pages fade and slide every few seconds), the
/// tokens' sunken tint with a hairline rim.
class _ArtChip extends StatelessWidget {
  const _ArtChip({required this.child, this.padding = EdgeInsets.zero});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: KColors.sunken.withValues(alpha: .55),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: KColors.overlay(.16)),
    ),
    child: Padding(padding: padding, child: child),
  );
}

/// A small label on the art.
class _Label extends StatelessWidget {
  const _Label({super.key, required this.text, required this.tv});

  final String text;
  final bool tv;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _ArtChip(
      padding: EdgeInsets.symmetric(horizontal: tv ? 10 : 8, vertical: 3),
      child: Text(
        text,
        maxLines: 1,
        style: theme.textTheme.labelSmall?.copyWith(
          color: KColors.onArt,
          fontWeight: FontWeight.w600,
          letterSpacing: .2,
        ),
      ),
    );
  }
}

/// A round arrow over the art (pointer and touch; the remote uses
/// Left and Right on the page). No tooltip: the card sits above the
/// navigator's overlay.
class _Arrow extends StatelessWidget {
  const _Arrow({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Semantics(
          button: true,
          label: tooltip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: _ArtChip(
              child: SizedBox(
                width: 32,
                height: 32,
                child: Icon(icon, size: 22, color: KColors.onArt),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
