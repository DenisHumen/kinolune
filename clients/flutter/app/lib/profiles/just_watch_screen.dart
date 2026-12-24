// SPDX-License-Identifier: MPL-2.0
//
// The "just watch" mode of a profile (UI-047): for children and elderly
// people. Instead of the app shell, one screen of large cards: Continue,
// One more episode (Up Next) and favourites. No navigation, settings,
// search or item menus; a card plays at once. The only other control is
// "Leave": the profile picker, where leaving this profile asks for the
// parent (adult) PIN ([ProfileController.needsFor]).

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/home_feed.dart';
import '../screens/playback.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/art_room.dart';
import '../widgets/focusable.dart';
import '../widgets/moon.dart';
import '../widgets/format.dart';
import 'profile_avatar.dart';
import 'profile_picker.dart';

/// Key of the "Leave" button.
const justWatchExitKey = ValueKey('just-watch-exit');

class JustWatchScreen extends StatefulWidget {
  const JustWatchScreen({super.key});

  @override
  State<JustWatchScreen> createState() => _JustWatchScreenState();
}

class _JustWatchScreenState extends State<JustWatchScreen> {
  Library? _lib;
  late HomeFeed _feed;
  late Stream<List<ContinueEntry>> _continue;
  late Stream<List<UpNextEntry>> _upNext;
  late Stream<List<LibraryItem>> _favorites;

  /// The card that is pointed at or in focus: the lamp of the page
  /// (DSN-054). Before that, the first one.
  final _lit = ValueNotifier<String?>(null);

  @override
  void dispose() {
    _lit.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lib = Services.of(context).library;
    if (identical(lib, _lib)) return;
    _lib = lib;
    _feed = HomeFeed(lib);
    // Library titles only: no Twitch VODs in this mode.
    _continue = _feed.continueRow(extra: const []);
    _upNext = _feed.upNext();
    _favorites = switch (lib) {
      final LibraryLists l => l.favorites(),
      _ => Stream.value(const <LibraryItem>[]),
    };
  }

  String? _first;

  void _leave() => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const ProfilePickerScreen()),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final services = Services.of(context);
    final active = services.profileControl.active;
    return Scaffold(
      key: const ValueKey('just-watch-screen'),
      body: SafeArea(
        child: StreamBuilder<List<ContinueEntry>>(
          stream: _continue,
          builder: (context, c) => StreamBuilder<List<UpNextEntry>>(
            stream: _upNext,
            builder: (context, n) => StreamBuilder<List<LibraryItem>>(
              stream: _favorites,
              builder: (context, f) {
                final cont = c.data ?? const <ContinueEntry>[];
                final next = n.data ?? const <UpNextEntry>[];
                final favs = f.data ?? const <LibraryItem>[];
                final loading =
                    c.connectionState == ConnectionState.waiting ||
                    f.connectionState == ConnectionState.waiting;
                final empty = cont.isEmpty && next.isEmpty && favs.isEmpty;
                var first = true;
                bool takeFirst(String id) {
                  final r = first;
                  if (r) _first = id;
                  first = false;
                  return r;
                }

                return ListView(
                  padding: EdgeInsets.only(bottom: d.bottomOf(context) + 24),
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        d.pageInsets.left,
                        d.isTv ? 24 : 16,
                        d.pageInsets.right,
                        d.isTv ? 16 : 20,
                      ),
                      child: Row(
                        children: [
                          if (active != null) ...[
                            ProfileAvatar.of(active, size: d.isTv ? 64 : 56),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Text(
                                profileName(l, active),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineLarge,
                              ),
                            ),
                          ] else
                            const Spacer(),
                          KButton(
                            key: justWatchExitKey,
                            icon: Icons.lock_outline_rounded,
                            label: l.justWatchExit,
                            onPressed: _leave,
                          ),
                        ],
                      ),
                    ),
                    if (empty && !loading)
                      SizedBox(
                        height: MediaQuery.sizeOf(context).height * .72,
                        child: MoonPage(
                          key: const ValueKey('just-watch-empty'),
                          title: l.justWatchEmptyTitle,
                          message: l.justWatchEmptyMessage,
                        ),
                      ),
                    if (cont.isNotEmpty)
                      _BigRow(
                        key: const ValueKey('just-watch-continue'),
                        title: l.justWatchContinue,
                        children: [
                          for (final e in cont)
                            if (e.item case final item?)
                              _BigCard(
                                key: ValueKey('just-watch-continue-${e.id}'),
                                id: 'just-watch-continue-${e.id}',
                                lit: _lit,
                                first: () => _first,
                                autofocus: takeFirst(
                                  'just-watch-continue-${e.id}',
                                ),
                                seed: e.id,
                                imageUrl: e.imageUrl,
                                title: e.title,
                                subtitle: e.kind == ContinueKind.episode
                                    ? '${episodeCode(l, item)} · '
                                          '${formatRemaining(l, e.progress)}'
                                    // UI-056: «всего … · осталось …».
                                    : formatMovieProgress(l, e.progress),
                                progress: e.progress.fraction,
                                onTap: () => playVideo(
                                  context,
                                  item,
                                  startPositionMs: e.progress.positionMs,
                                ),
                              ),
                        ],
                      ),
                    if (next.isNotEmpty)
                      _BigRow(
                        key: const ValueKey('just-watch-up-next'),
                        title: l.justWatchUpNext,
                        children: [
                          for (final e in next)
                            _BigCard(
                              key: ValueKey('just-watch-next-${e.episode.id}'),
                              id: 'just-watch-next-${e.episode.id}',
                              lit: _lit,
                              first: () => _first,
                              autofocus: takeFirst(
                                'just-watch-next-${e.episode.id}',
                              ),
                              seed: e.episode.id,
                              imageUrl:
                                  e.episode.backdropUrl ?? e.show.backdropUrl,
                              title: e.show.title,
                              subtitle:
                                  '${episodeCode(l, e.episode)} · '
                                  '${e.episode.title}',
                              onTap: () => playVideo(context, e.episode),
                            ),
                        ],
                      ),
                    if (favs.isNotEmpty)
                      _BigRow(
                        key: const ValueKey('just-watch-favorites'),
                        title: l.justWatchFavorites,
                        children: [
                          for (final item in favs)
                            _BigCard(
                              key: ValueKey('just-watch-fav-${item.id}'),
                              id: 'just-watch-fav-${item.id}',
                              lit: _lit,
                              first: () => _first,
                              autofocus: takeFirst('just-watch-fav-${item.id}'),
                              seed: item.id,
                              imageUrl: item.backdropUrl ?? item.posterUrl,
                              title: item.title,
                              subtitle: item.year == null
                                  ? null
                                  : '${item.year}',
                              onTap: () => playJustWatch(context, item),
                            ),
                        ],
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Plays a favourite at once: a movie or episode from its position, a show
/// from the episode to watch next (the started one, else the first not
/// watched, else the first).
Future<void> playJustWatch(BuildContext context, LibraryItem item) async {
  if (item.kind != ItemKind.show) {
    final p = await Services.read(context).library.progress(item.id);
    if (!context.mounted) return;
    return playVideo(context, item, startPositionMs: resumePositionMs(p));
  }
  final lib = Services.read(context).library;
  final episodes = await lib.episodes(item.id).first;
  if (episodes.isEmpty || !context.mounted) return;
  LibraryItem? target;
  var start = 0;
  for (final e in episodes) {
    final p = await lib.progress(e.id);
    if (p == null || !p.watched) {
      target = e;
      start = resumePositionMs(p);
      break;
    }
  }
  if (!context.mounted) return;
  return playVideo(context, target ?? episodes.first, startPositionMs: start);
}

/// A titled horizontal row of [_BigCard]s.
class _BigRow extends StatelessWidget {
  const _BigRow({super.key, required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final width = _cardWidth(context);
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 24 : 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(
              left: d.pageInsets.left,
              right: d.pageInsets.right,
              bottom: 12,
            ),
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
          SizedBox(
            height: width * 9 / 16 + (d.isTv ? 20 : 8),
            child: FocusTraversalGroup(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                clipBehavior: Clip.none,
                padding: EdgeInsets.only(
                  left: d.pageInsets.left,
                  right: d.pageInsets.right,
                  top: d.isTv ? 10 : 4,
                ),
                itemCount: children.length,
                separatorBuilder: (_, _) => SizedBox(width: d.gap * 1.5),
                itemBuilder: (_, i) =>
                    SizedBox(width: width, child: children[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Large cards: on a phone nearly the whole width (the next one peeks
  /// in), elsewhere about twice the Home card.
  static double _cardWidth(BuildContext context) {
    final d = KDensity.of(context);
    final screen = MediaQuery.sizeOf(context).width;
    if (d.isPhone) {
      return (screen - d.pageInsets.left - d.pageInsets.right - 40).clamp(
        200.0,
        560.0,
      );
    }
    return (d.landscapeWidth * 1.8).clamp(320.0, screen * 0.6);
  }
}

/// A large 16:9 card with the title on the picture. The lamp of the page
/// lights it and has the one ring: what is pressed, and how far it was
/// watched.
class _BigCard extends StatelessWidget {
  const _BigCard({
    super.key,
    required this.id,
    required this.lit,
    required this.first,
    required this.seed,
    required this.title,
    required this.onTap,
    this.imageUrl,
    this.subtitle,
    this.progress,
    this.autofocus = false,
  });

  final String id;
  final ValueNotifier<String?> lit;

  /// The card that is the lamp before any is pointed at.
  final String? Function() first;
  final String seed;
  final String title;
  final String? subtitle;
  final String? imageUrl;
  final double? progress;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final radius = d.isPhone ? 20.0 : 24.0;
    const shadow = [Shadow(blurRadius: 10, color: Colors.black87)];
    return ValueListenableBuilder<String?>(
      valueListenable: lit,
      builder: (context, now, _) {
        final lamp = (now ?? first()) == id;
        final card = KFocusable(
          autofocus: autofocus,
          onActivate: onTap,
          radius: radius,
          semanticLabel: subtitle == null ? title : '$title, $subtitle',
          onHighlightChange: (v) {
            if (v) lit.value = id;
          },
          builder: (context, focused) => ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Artwork(url: imageUrl, seed: seed, style: ArtStyle.backdrop),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: [.25, 1],
                        colors: [Colors.transparent, KColors.scrimStrong],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 18,
                    right: 18,
                    bottom: 16,
                    child: Row(
                      children: [
                        _PlayDisc(lamp: lamp, progress: progress),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style:
                                    (d.isPhone
                                            ? theme.textTheme.headlineSmall
                                            : theme.textTheme.headlineLarge)
                                        ?.copyWith(
                                          color: KColors.onArt,
                                          fontWeight: FontWeight.w700,
                                          shadows: shadow,
                                        ),
                              ),
                              if (subtitle case final s?)
                                Text(
                                  s,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    color: KColors.onArt,
                                    shadows: shadow,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        return Stack(
          clipBehavior: Clip.none,
          children: [
            if (lamp)
              Positioned.fill(
                child: IgnorePointer(
                  child: ArtRoomSource(
                    backdropUrl: imageUrl,
                    posterUrl: null,
                    seed: seed,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            // Seen from the sofa the others step back into the dark.
            AnimatedOpacity(
              opacity: lamp || !d.isTv ? 1 : .62,
              duration: PaMotion.of(context).normal,
              child: card,
            ),
          ],
        );
      },
    );
  }
}

/// «Play», the same on every card; on the lit one with the ring of light.
class _PlayDisc extends StatelessWidget {
  const _PlayDisc({required this.lamp, this.progress});

  final bool lamp;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final side = KDensity.of(context).isPhone ? 52.0 : 60.0;
    final sign = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: KColors.lens.withValues(alpha: lamp ? 1 : .72),
      ),
      child: Icon(
        Icons.play_arrow_rounded,
        size: side * .54,
        color: KColors.onArt,
      ),
    );
    return SizedBox.square(
      dimension: side,
      child: lamp || progress != null
          ? PaMoonRing(
              progress: progress,
              active: lamp,
              gain: lamp ? 1 : .7,
              scale: side / 44,
              child: sign,
            )
          : sign,
    );
  }
}
