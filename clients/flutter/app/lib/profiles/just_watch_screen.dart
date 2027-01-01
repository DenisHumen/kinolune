// SPDX-License-Identifier: MPL-2.0
//
// The "just watch" mode of a profile (UI-047): for children and elderly
// people. Instead of the app shell, one screen of large cards: Continue,
// One more episode (Up Next) and favourites. No navigation, settings,
// search or item menus; a card plays at once. The other controls are for a
// grown-up and ask for the parent PIN: "Leave", the profile picker
// ([ProfileController.needsFor]), and under the cards "Choose films", the
// favourites of the profile (UI-084).
//
// BUG-272: links reach this screen, too. It plays what its cards may play
// and drops the rest, so nothing waits for the profile of the parent.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaWaiting;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../platform/android_tv.dart';
import '../platform/app_links.dart';
import '../platform/outside_start.dart';
import '../remote/watch_library.dart';
import '../screens/home_feed.dart';
import '../screens/library_item_menu.dart' show playLibraryItem;
import '../screens/playback.dart';
import '../screens/video_opening.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/art_room.dart';
import '../widgets/focusable.dart';
import '../widgets/moon.dart';
import '../widgets/format.dart';
import '../widgets/local_pictures.dart';
import '../widgets/waiting.dart';
import 'just_watch_pick_screen.dart';
import 'profile_avatar.dart';
import 'profile_controller.dart';
import 'profile_picker.dart';

/// Key of the "Leave" button.
const justWatchExitKey = ValueKey('just-watch-exit');

/// Key of the "Choose films" button (UI-084).
const justWatchPickKey = ValueKey('just-watch-pick');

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

  ProfileController? _lock;
  LaunchLinks? _links;
  AndroidTvLauncher? _androidLinks;

  /// Links that came under the App Lock pad. Kept here and not in the queue:
  /// they go away with this profile.
  final _underLock = <AppLink>[];

  /// The card that is pointed at or in focus: the lamp of the page
  /// (DSN-054). Before that, the first one.
  final _lit = ValueNotifier<String?>(null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_lock == null) _startLinks();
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

  void _startLinks() {
    final services = Services.read(context);
    _lock = services.profileControl..addListener(_onLock);
    AppLinkQueue.instance.attach(_take);
    Future<void> add(AppLink link) async => AppLinkQueue.instance.add(link);
    if (launchLinksPlatform) {
      (_links = LaunchLinks(onLink: add)).start().ignore();
    } else if (!kIsWeb && Platform.isAndroid) {
      _androidLinks = AndroidTvLauncher(
        services: services,
        onLink: add,
        publish: false,
      )..start().ignore();
    }
  }

  void _onLock() {
    if (_lock!.locked || _underLock.isEmpty) return;
    final links = [..._underLock];
    _underLock.clear();
    links.forEach(_open);
  }

  /// Always taken: what may not play here must not wait for the next shell.
  Future<bool> _take(AppLink link) async {
    // The one of a cold start comes before the first frame.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return true;
    _lock!.locked ? _underLock.add(link) : _open(link);
    return true;
  }

  void _open(AppLink link) => unawaited(
    _play(link).catchError((Object e) {
      debugPrint('Just watch: link failed: ${e.runtimeType}');
    }),
  );

  Future<void> _play(AppLink link) async {
    final services = Services.read(context);
    final start = OutsideStart();
    // What was started last plays already; the film that is open here may
    // have no card any more: paused at its start or near its end.
    final playing = playingTitle(services);
    if (playing != null &&
        (link is ContinueLink || link is PlayLink && link.id == playing)) {
      start.take();
      return playOn(services);
    }
    final item = switch (link) {
      PlayLink(:final id) => await WatchLibrary(
        services,
      ).startable(id, shows: true),
      ContinueLink() =>
        (await _feed.continueRow(extra: const []).first)
            .map((e) => e.item)
            .nonNulls
            .where((i) => i.kind != ItemKind.track)
            .firstOrNull,
      _ => null,
    };
    if (item == null) return;
    // App Lock may have closed meanwhile.
    await unlocked(services.profileControl);
    await start.asking(() async {
      if (!mounted || !start.takeToAsk(context)) return;
      if (await playsHere(services, item)) return playOn(services);
      if (!mounted) return;
      await playLibraryItem(
        context,
        item,
        wanted: () => start.wanted && !services.profileControl.locked,
        clear: () async => mounted && await start.clear(context),
      );
    });
  }

  @override
  void dispose() {
    _lock?.removeListener(_onLock);
    _links?.dispose();
    _androidLinks?.dispose();
    AppLinkQueue.instance.detach(_take);
    _lit.dispose();
    super.dispose();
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
      // UI-076: Back takes back a press on a film that still waits.
      body: ValueListenableBuilder<bool>(
        valueListenable: VideoOpening.waits,
        builder: (context, waits, page) => PopScope(
          canPop: !waits,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) VideoOpening.drop();
          },
          child: page!,
        ),
        child: SafeArea(
          // UI-080: the sides are in pageInsets.
          left: false,
          right: false,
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

                  final canPick = _lib is LibraryLists;
                  Widget pick({bool primary = false}) => KButton(
                    key: justWatchPickKey,
                    icon: Icons.playlist_add_check_rounded,
                    label: l.justWatchPick,
                    primary: primary,
                    onPressed: () => unawaited(pickJustWatch(context)),
                  );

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
                            action: canPick ? pick(primary: true) : null,
                          ),
                        ),
                      if (empty && loading)
                        const _BigRowsWaiting(
                          key: ValueKey('just-watch-waiting'),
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
                                      // What is left, nothing before it: the
                                      // line is one, the letters large.
                                      : formatRemaining(l, e.progress),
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
                                key: ValueKey(
                                  'just-watch-next-${e.episode.id}',
                                ),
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
                                subtitle: upNextSubtitle(l, e),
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
                                autofocus: takeFirst(
                                  'just-watch-fav-${item.id}',
                                ),
                                seed: item.id,
                                imageUrl:
                                    item.backdropUrl ?? posterOf(context, item),
                                title: item.title,
                                subtitle: item.year == null
                                    ? null
                                    : '${item.year}',
                                onTap: () => playLibraryItem(context, item),
                              ),
                          ],
                        ),
                      if (canPick && !empty)
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            d.pageInsets.left,
                            8,
                            d.pageInsets.right,
                            0,
                          ),
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: pick(),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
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

/// Two [_BigRow]s that are being read.
class _BigRowsWaiting extends StatelessWidget {
  const _BigRowsWaiting({super.key});

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final width = _BigRow._cardWidth(context);
    return PaWaiting(
      label: context.l10n.libraryWaiting,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < 2; i++) ...[
            Padding(
              padding: d.pageSides.copyWith(bottom: 12),
              child: WaitingLine(
                width: 180,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            WaitingRow(
              titled: false,
              width: width,
              aspect: 16 / 9,
              captioned: false,
              gap: d.gap * 1.5,
              height: width * 9 / 16 + (d.isTv ? 20 : 8),
              bottom: d.isTv ? 24 : 28,
            ),
          ],
        ],
      ),
    );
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
          // On a TV the veil of the focus lies over the others.
          lift: true,
          semanticLabel: subtitle == null ? title : '$title, $subtitle',
          onHighlightChange: (v) {
            if (v) lit.value = id;
          },
          // The label above says it all, once.
          builder: (context, focused) => ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Artwork(
                      url: imageUrl,
                      seed: seed,
                      style: ArtStyle.backdrop,
                    ),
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
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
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
            card,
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
