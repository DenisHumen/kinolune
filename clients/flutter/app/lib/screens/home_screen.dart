// SPDX-License-Identifier: MPL-2.0
//
// Home (UI-007), one smart Home of redesign v2 (DSN-030, vision-v2): a
// cinematic hero (what the user was watching, else the focused title) with
// one main action, then rows instead of separate sections — «Сейчас в
// эфире» (TWI-046, the first row while Streams is on), Continue, Up Next,
// recently added, favorites, the Trakt watchlist, Movies, Shows, smart
// shelves pinned to Home, genres, «Мои видео» (LIB-025), music, audiobooks
// and sources. Each row follows its own library stream ([HomeFeed]), so a
// change (saved progress, a watcher rescan) updates that row in place.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../account/start_sign_in.dart';
import '../diagnostics/install_count_notice.dart';
import '../files/file_size.dart' show fileSize;
import '../files/files_controller.dart' show UploadJob, UploadState;
import '../files/library_upload.dart'
    show WhereFilmsGo, chooseForLibrary, openDownloadsScreen;
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/while_seen.dart';
import '../platform/picked_playlist.dart';
import '../plus/plus_free_end.dart';
import '../profiles/grown_ups_only.dart';
import '../review/frame_search_notice.dart';
import '../review/hash_notices.dart';
import '../review/review_inbox_screen.dart';
import '../services/app_services.dart';
import '../shell/breakpoints.dart';
import '../sources/server_family.dart';
import '../sources/source_address.dart' show playlistDisplay;
import '../sources/source_manager.dart' show SourceType;
import '../sources/source_text.dart' show sourcePlaceIcon, sourceSpokenName;
import '../start/first_frame.dart';
import '../sync/family_join.dart' show HomeFamilyBanner;
import '../sync/handoff_ui.dart';
import '../start/start_trace.dart';
import '../sync/live_progress.dart';
import '../sync/own_devices_cards.dart';
import '../theme/kinolune_theme.dart';
import '../tv_mode/home/tv_dense.dart';
import '../tv_mode/home/tv_first_cards.dart';
import '../tv_mode/home/tv_first_row.dart';
import '../tv_mode/home/tv_wall_page.dart';
import '../tv_mode/home/tv_found_sources.dart';
import '../tv_mode/home/tv_turn.dart';
import '../trakt/trakt_shelf.dart';
import '../twitch/twitch_service.dart' show TwitchPlayTarget;
import '../shell/glass_nav_bar.dart' show BelowBar;
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/genre_names.dart';
import '../widgets/hero_scrim.dart';
import '../widgets/library_empty_reason.dart';
import '../widgets/local_pictures.dart';
import '../widgets/pad_unless_empty.dart';
import '../widgets/reach_art.dart';
import '../widgets/moon.dart';
import '../widgets/waiting.dart';
import 'add_source_dialog.dart' show showAddSourceDialog;
import 'audiobooks/audiobooks_screen.dart' show BooksRow;
import 'file_browser_screen.dart';
import 'drive_disc.dart' show DriveDiscRows;
import 'home_continue_vod.dart';
import 'home_feed.dart';
import 'home_for_you.dart';
import 'home_live_shelf.dart';
import 'library_item_menu.dart';
import 'music/album_menu.dart' show showAlbumMenuOf;
import 'onboarding_screen.dart' show FoundNearbyButton, openOnboarding;
import 'own_videos.dart';
import 'playback.dart';
import 'routes.dart';
import 'search_start.dart' show searchCardMenu;
import 'server_setup_screen.dart' show ServerFoundBanner;
import 'sources_screen.dart';
import 'title_banner.dart';
import 'title_facts.dart';
import 'twitch/twitch_play.dart' show playTwitch;
import 'video_playlists.dart' show VideoPlaylistsRow;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.onOpenSection, this.continueSources});

  /// Switches the shell to a section (1 = Movies, 2 = Shows, 3 = Music,
  /// 4 = Audiobooks).
  final ValueChanged<int>? onOpenSection;

  /// Extra Continue entries from outside the library (Twitch VODs, later).
  ///
  /// Called once per library (Home keeps one Continue subscription for the
  /// hero and the row, not one per build of the row), so every source must
  /// return a reactive stream that emits again when its entries change or
  /// it is switched on/off; a one-shot snapshot would go stale.
  final List<ContinueSource> Function()? continueSources;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// What the hero shows (DSN-030): a title, and how its main button plays
/// it — from a saved position ([resume]), the next episode ([next]) or
/// from the start.
class _HeroPick {
  const _HeroPick(this.item, {this.resume, this.next, this.chosen = false});

  /// The next title of a franchise can be a movie: it is no episode then.
  _HeroPick.upNext(UpNextEntry e)
    : this(e.show, next: e.episode.kind == ItemKind.episode ? e.episode : null);

  /// The movie or the show: artwork, title, overview.
  final LibraryItem item;

  /// «Продолжить»: the Continue entry the button plays from.
  final ContinueEntry? resume;

  /// Up Next: the episode the button plays.
  final LibraryItem? next;

  /// A poster under the pointer or the focus (BUG-203): its trailer may
  /// play. The cards of «Continue» say more in their own preview.
  final bool chosen;

  String get key => '${item.id}|${resume?.id}|${next?.id}';
}

class _HomeScreenState extends State<HomeScreen> {
  final _featured = ValueNotifier<_HeroPick?>(null);
  final _continue = ValueNotifier<List<ContinueEntry>>(const []);

  /// Null until it is read.
  final _next = ValueNotifier<List<UpNextEntry>?>(null);

  /// UI-076: the Continue row was read (or failed): the hero is known.
  bool _continueRead = false;

  /// Null until they are read.
  final _recent = ValueNotifier<List<HomeShelf>?>(null);
  final _shelves = ValueNotifier<List<HomeShelf>?>(null);

  /// All of the favourites, for the wall behind their shelf (DSN-065).
  final _starred = ValueNotifier<List<LibraryItem>?>(null);
  final _debounce = Debouncer(const Duration(milliseconds: 200));

  /// A wall of a TV is over Home and shows its lists.
  final _wallOpen = ValueNotifier(false);

  /// The library changed: rows of this screen were read again.
  late final _rowsRead = Listenable.merge([_continue, _next, _recent]);

  /// The hero's main button, or «Добавить источник» of an empty Home: the
  /// first stop of the remote in the page (DSN-028 №1; TV starts in the
  /// menu, 01 §4.2, and Down lands here).
  final _mainAction = FocusNode(debugLabel: 'home-main-action');

  StreamSubscription<List<ContinueEntry>>? _continueSub;
  StreamSubscription<List<UpNextEntry>>? _nextSub;
  StreamSubscription<List<HomeShelf>>? _recentSub, _shelvesSub;
  StreamSubscription<List<LibraryItem>>? _starredSub;
  Library? _lib;
  late HomeFeed _feed;
  Stream<LibraryPage>? _movies, _shows;
  Stream<List<LibraryItem>>? _tracks;

  /// The titles and the music last read: a refresh that failed has none, and
  /// Home keeps these (BUG-731).
  final _pages = <ItemKind, LibraryPage>{};
  List<LibraryItem>? _lastTracks;

  LibraryPage? _page(ItemKind kind, AsyncSnapshot<LibraryPage> snap) {
    if (snap.data case final page?
        // Until the first answer it is of the library before.
        when snap.connectionState != ConnectionState.waiting) {
      _pages[kind] = page;
    }
    return snap.data ?? _pages[kind];
  }

  List<LibraryItem> _music(AsyncSnapshot<List<LibraryItem>> snap) {
    if (snap.data case final tracks?
        when snap.connectionState != ConnectionState.waiting) {
      _lastTracks = tracks;
    }
    return snap.data ?? _lastTracks ?? const [];
  }

  /// «Больше полок» of a TV (DSN-073): this page is there while it changes.
  ValueNotifier<bool>? _dense;
  void _onDense() => setState(() {});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    if (!identical(services.tvMode.denseHome, _dense)) {
      _dense?.removeListener(_onDense);
      _dense = services.tvMode.denseHome..addListener(_onDense);
    }
    final lib = services.library;
    if (!identical(lib, _lib)) _readLibrary(services, lib);
  }

  /// Reads everything of [lib] (again after a failure).
  void _readLibrary(AppServices services, Library lib) {
    _pages.clear();
    _lastTracks = null;
    _lib = lib;
    final family = services.serverFamily;
    // SRV-025: the servers' titles join the rows.
    _feed = family == null
        ? HomeFeed(
            lib,
            watchedLast: services.watchedLast,
            hidden: services.continueHidden,
          )
        : HomeFeed(
            lib,
            catalog: FamilyHomeCatalog(homeCatalogFor(lib), family),
            extraChanges: family.changes,
            watchedLast: services.watchedLast,
            hidden: services.continueHidden,
          );
    _movies = whileSeen(context, () => homeTitles(lib, ItemKind.movie, family));
    _shows = whileSeen(context, () => homeTitles(lib, ItemKind.show, family));
    _tracks = whileSeen(context, lib.tracks);
    // One subscription for the hero and the Continue row (QA-006: the
    // row leaves and re-enters the list while scrolling).
    unawaited(_continueSub?.cancel());
    _continue.value = const [];
    final feed = _feed;
    _continueSub =
        whileSeen(
          context,
          () => feed.continueRow(
            extra: widget.continueSources?.call() ?? const [],
          ),
          kept: _wallOpen,
        ).listen((v) {
          _continue.value = v;
          _continueKnown();
        }, onError: (Object _) => _continueKnown());
    unawaited(_nextSub?.cancel());
    _nextSub = _follow(whileSeen(context, feed.upNext, kept: _wallOpen), _next);
    unawaited(_shelvesSub?.cancel());
    unawaited(_recentSub?.cancel());
    _recentSub = _follow(whileSeen(context, feed.recentShelves), _recent);
    _shelvesSub = _follow(whileSeen(context, feed.moreShelves), _shelves);
    unawaited(_starredSub?.cancel());
    _starredSub = _follow(
      whileSeen(context, feed.allFavorites, kept: _wallOpen),
      _starred,
    );
  }

  @override
  void dispose() {
    _dense?.removeListener(_onDense);
    unawaited(_continueSub?.cancel());
    unawaited(_recentSub?.cancel());
    unawaited(_nextSub?.cancel());
    unawaited(_shelvesSub?.cancel());
    unawaited(_starredSub?.cancel());
    _debounce.dispose();
    _featured.dispose();
    _continue.dispose();
    _recent.dispose();
    _next.dispose();
    _shelves.dispose();
    _starred.dispose();
    _wallOpen.dispose();
    _mainAction.dispose();
    super.dispose();
  }

  static StreamSubscription<List<T>> _follow<T>(
    Stream<List<T>> rows,
    ValueNotifier<List<T>?> to,
  ) {
    to.value = null;
    return rows.listen(
      (v) => to.value = v,
      onError: (Object _) => to.value ??= const [],
    );
  }

  void _continueKnown() {
    if (_continueRead || !mounted) return;
    setState(() => _continueRead = true);
  }

  void _feature(_HeroPick pick, bool focused) {
    if (focused) _debounce(() => _featured.value = pick);
  }

  @override
  Widget build(BuildContext context) {
    final family = Services.of(context).serverFamily;
    return StreamBuilder<LibraryPage>(
      stream: _movies,
      builder: (context, moviesSnap) => StreamBuilder<LibraryPage>(
        stream: _shows,
        builder: (context, showsSnap) => StreamBuilder<List<LibraryItem>>(
          stream: _tracks,
          builder: (context, tracksSnap) => ListenableBuilder(
            // SRV-025: one library of the user's servers.
            listenable: family ?? const _NoChanges(),
            builder: (context, _) {
              // UI-076: nothing for the first moment, not «the library is
              // empty» or a hero that changes a frame later.
              // The music decides only when there is nothing else: its row
              // is far down, and all of its tracks may take a while.
              bool known(AsyncSnapshot<Object?> s) => s.hasData || s.hasError;
              final moviesPage = _page(ItemKind.movie, moviesSnap);
              final showsPage = _page(ItemKind.show, showsSnap);
              final films =
                  (moviesPage?.items.isNotEmpty ?? false) ||
                  (showsPage?.items.isNotEmpty ?? false);
              final read =
                  known(moviesSnap) &&
                  known(showsSnap) &&
                  (films || known(tracksSnap));
              if (!read || !_continueRead) {
                return _HomeWaiting(
                  key: const ValueKey('home-waiting'),
                  goesOn: _continue.value.isNotEmpty,
                );
              }
              StartTrace.instance.mark('home');
              List<LibraryItem> titles(ItemKind kind, LibraryPage? page) {
                final own = page?.items ?? const <LibraryItem>[];
                return family?.merge(kind, own) ?? own;
              }

              // With those of the servers the list is whole; else it is the
              // first page, and the library says how many there are.
              int total(List<LibraryItem> all, LibraryPage? p) =>
                  math.max(all.length, p?.total ?? 0);
              final movies = titles(ItemKind.movie, moviesPage);
              final shows = titles(ItemKind.show, showsPage);
              return _build(
                context,
                movies,
                shows,
                _music(tracksSnap),
                totals: (total(movies, moviesPage), total(shows, showsPage)),
                failed:
                    moviesSnap.hasError ||
                    showsSnap.hasError ||
                    tracksSnap.hasError,
              );
            },
          ),
        ),
      ),
    );
  }

  /// The name of [job] and how much of it is there.
  static String _sentText(BuildContext context, UploadJob job) {
    final l = context.l10n;
    if (job.state == UploadState.failed) return l.libUploadWillResume;
    final locale = Localizations.localeOf(context);
    return job.size > 0
        ? '${job.name}\n${fileSize(l, locale, job.done)} / '
              '${fileSize(l, locale, job.size)}'
        : job.name;
  }

  Widget _empty(BuildContext context, {required bool failed}) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final services = Services.of(context);
    final restricted = services.profileControl.restricted;
    final why = restricted ? null : whyLibraryEmpty(services, l);
    // DSN-028 №4: one clear way to fix it — add a source; or what is
    // on the network already (UI-042). SRV-021: a Kinolune server
    // without an owner, to set up. [signIn]: Apple and Google first, the
    // ways without an account below (BUG-488).
    Widget? action(bool signIn, {bool send = false}) => restricted
        ? null
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: d.isTv
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              if (signIn) ...[
                const StartSignIn(key: ValueKey('home-sign-in')),
                const SizedBox(height: 20),
                Semantics(
                  header: true,
                  child: Text(
                    l.accountWithout,
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(color: KColors.textSecondary),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              const ServerFoundBanner(),
              if (d.isTv) const TvFoundSources(),
              Wrap(
                alignment: d.isTv ? WrapAlignment.start : WrapAlignment.center,
                spacing: d.isTv ? 20 : 12,
                runSpacing: 10,
                children: [
                  if (why?.trouble ?? false)
                    KButton(
                      key: const ValueKey('home-open-sources'),
                      label: l.homeSources,
                      icon: Icons.folder_open_rounded,
                      lens: true,
                      focusNode: _mainAction,
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SourcesScreen(),
                        ),
                      ),
                    ),
                  // SRV-037: the folder is there and empty: films go into it
                  // right from here.
                  if (send)
                    Builder(
                      builder: (context) => KButton(
                        key: const ValueKey('home-send-films'),
                        label: l.homeAddSource,
                        icon: Icons.add_rounded,
                        lens: true,
                        focusNode: _mainAction,
                        onPressed: () => unawaited(chooseForLibrary(context)),
                      ),
                    ),
                  KButton(
                    key: const ValueKey('home-add-source'),
                    label: send ? l.homeAddOther : l.homeAddSource,
                    icon: send ? Icons.folder_open_rounded : Icons.add_rounded,
                    lens:
                        !send &&
                        !signIn &&
                        !(why?.trouble ?? false) &&
                        !(why?.searching ?? false),
                    tall: send || signIn || (why?.trouble ?? false),
                    focusNode: send || (why?.trouble ?? false)
                        ? null
                        : _mainAction,
                    onPressed: () => showAddSourceDialog(context),
                  ),
                  // What is near is in «Another folder or server» too.
                  if (!d.isTv && !send)
                    const FoundNearbyButton(key: ValueKey('home-find-sources'))
                  // The code for a phone of the user, which brings its
                  // sources with their passwords (UI-046).
                  else if (d.isTv &&
                      Services.of(context).sync.available &&
                      !Services.of(context).sync.paired)
                    KButton(
                      key: const ValueKey('home-from-phone'),
                      label: l.tvAddFromPhone,
                      icon: Icons.smartphone_rounded,
                      tall: true,
                      onPressed: () => unawaited(openOnboarding(context)),
                    ),
                  // PKG-013: who skipped the setup and has no films
                  // at hand still sees what the app does.
                  if (services.openDemo case final demo? when why == null)
                    KButton(
                      key: const ValueKey('home-try-demo'),
                      label: l.homeTryDemo,
                      icon: Icons.play_circle_outline_rounded,
                      onPressed: () => unawaited(demo()),
                    ),
                ],
              ),
            ],
          );
    // BUG-731: a library that was not read is not an empty one.
    final error = EmptyState(
      key: const ValueKey('home-error'),
      icon: Icons.error_outline,
      title: l.searchGenreFailed,
      action: KButton(
        key: const ValueKey('home-retry'),
        focusNode: _mainAction,
        icon: Icons.refresh_rounded,
        label: l.commonScreenErrorRetry,
        onPressed: () =>
            setState(() => _readLibrary(services, services.library)),
      ),
    );
    // LIB-025: only the user's own clips — show them, not "empty".
    final empty = SignInFirst(
      builder: (context, offered) {
        final signIn = offered && !restricted && why == null;
        Widget page(Widget? actions, {UploadJob? sent}) => HomeOwnVideosOrEmpty(
          below: actions,
          // DSN-054: the glass moon is the lamp of a Home without films.
          empty: MoonPage(
            key: const ValueKey('home-empty'),
            // Three buttons, one under the other on a phone (BUG-650).
            wordsRoom: signIn
                ? (d.isPhone ? 500 : 420)
                : d.isPhone
                ? 370
                : 290,
            title: sent != null
                ? l.homeEmptySending
                : why?.title ??
                      (d.isTv && !restricted
                          ? l.tvEmptyTitle
                          : l.homeEmptyTitle),
            seeking: sent == null && (why?.searching ?? false),
            // BUG-337: the sources are the parent's to choose.
            message: sent != null
                ? _sentText(context, sent)
                : restricted
                ? l.profilesKidEmptyHint
                : why != null
                ? why.message
                // The phrase of a TV says it already.
                : d.isTv
                ? null
                : signIn
                ? l.homeEmptySignIn
                : l.homeEmptyMessage,
            action: actions,
          ),
        );
        // Only where the folders were read and hold nothing.
        final nothing = why != null && !why.trouble && !why.searching;
        if (!nothing) return page(action(signIn));
        final files = services.filesControl;
        return WhereFilmsGo(
          builder: (context, send) => ListenableBuilder(
            listenable: Listenable.merge([files]),
            builder: (context, _) => switch (files?.sending) {
              // SRV-037: the first film is on its way, which may take an hour.
              final sent? => page(
                KButton(
                  key: const ValueKey('home-sent'),
                  label: l.libUploadOpenDownloads,
                  icon: Icons.download_rounded,
                  tall: true,
                  focusNode: _mainAction,
                  onPressed: () => openDownloadsScreen(context),
                ),
                sent: sent,
              ),
              null => page(action(signIn, send: send)),
            },
          ),
        );
      },
    );
    // TWI-046: live streams above an empty library too (a Streams-only
    // user); the row takes no room when there is nothing live.
    return BelowBar(
      // One page: a card opened with «Подробнее» on the smallest phone is
      // taller than the room (BUG-456). Without cards nothing scrolls here.
      child: CustomScrollView(
        primary: false,
        slivers: [
          SliverToBoxAdapter(
            child:
                // Clear of the status bar and of the round profile button of a
                // phone, once, and only when there is a card (BUG-436).
                PadUnlessEmpty(
                  padding: EdgeInsets.only(
                    top: d.safeTop(context) + (d.isPhone ? 40 : 0),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const HomeLiveShelf(key: ValueKey('home-live')),
                      // PLAY-020: a disc needs no library.
                      DriveDiscRows(
                        margin: EdgeInsets.fromLTRB(
                          d.pageInsets.left,
                          0,
                          d.pageInsets.right,
                          d.rowGap,
                        ),
                      ),
                      // BUG-072: another device of the user's is on the LAN.
                      const GrownUpsOnly(child: HomeFamilyBanner()),
                      // SUB-043: a source the other devices removed, cloud sync
                      // on.
                      const GrownUpsOnly(child: HomeOwnDevices()),
                      // SUB-028: free Kinolune+ is ending.
                      const GrownUpsOnly(child: PlusFreeEndBanner()),
                    ],
                  ),
                ),
          ),
          SliverLayoutBuilder(
            builder: (context, box) {
              final cards = box.precedingScrollExtent;
              final room = box.viewportMainAxisExtent - cards;
              return SliverToBoxAdapter(
                child: SizedBox(
                  height: cards > 0 ? math.max(room, 420) : room,
                  child: failed ? error : empty,
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _build(
    BuildContext context,
    List<LibraryItem> movies,
    List<LibraryItem> shows,
    List<LibraryItem> tracks, {
    required (int, int) totals,
    required bool failed,
  }) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final albums = groupAlbums(l, tracks);
    if (movies.isEmpty && shows.isEmpty && albums.isEmpty) {
      return CloudSaid(builder: (context) => _empty(context, failed: failed));
    }
    final initial = movies.isNotEmpty
        ? movies.first
        : (shows.isNotEmpty ? shows.first : null);
    final feed = _feed;
    final books = Services.of(context).audiobooks;
    // DSN-065: on a TV one low row under the picture of the film.
    final first = d.isTv && initial != null;
    final services = Services.of(context);
    final dense = first && services.tvMode.denseHome.value;
    final live = first && services.twitchShown.value
        ? HomeLiveController.of(services)
        : null;
    final list = ListView(
      key: const ValueKey('home-list'),
      padding: EdgeInsets.only(bottom: d.bottomOf(context) + 24),
      clipBehavior: Clip.none,
      children: [
        if (first)
          ListenableBuilder(
            listenable: Listenable.merge([_continue, _next, _recent, ?live]),
            builder: (context, _) => _HomePart(
              read: _next.value != null && _recent.value != null,
              child: _tvFirst(context, initial, live, dense: dense),
            ),
          )
        else if (initial != null)
          ListenableBuilder(
            listenable: Listenable.merge([_featured, _continue, _next]),
            // The hero may be the next episode: the first frame waits for it.
            builder: (context, _) => _HomePart(
              read: _next.value != null,
              child: _Hero(
                pick: _currentPick(initial),
                mainAction: _mainAction,
              ),
            ),
          )
        else
          SizedBox(height: d.safeTop(context)),
        // TWI-046: «Сейчас в эфире», the first row while Streams is on.
        ListenableBuilder(
          listenable: Listenable.merge([_continue, _next, ?live]),
          builder: (context, _) => HomeLiveShelf(
            key: const ValueKey('home-live'),
            shownAbove: live != null && _tvEntries().isEmpty,
          ),
        ),
        // SUB-043: a source the other devices removed, cloud sync on. Before
        // what only informs: a new device waits for the answer (BUG-721).
        const GrownUpsOnly(child: HomeOwnDevices()),
        // UI-085: why some of the cards have no colour.
        ServerOffNotice(
          margin: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            0,
            d.pageInsets.right,
            d.rowGap,
          ),
        ),
        // PLAY-020: the disc in the drive, while it is in.
        DriveDiscRows(
          key: const ValueKey('home-discs'),
          margin: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            0,
            d.pageInsets.right,
            d.rowGap,
          ),
        ),
        // SYNC-003: a title another paired device plays right now.
        const HandoffBanner(),
        // META-011: names an AniDB hash overrode, said once.
        const GrownUpsOnly(child: HashNoticesBanner()),
        // META-042: frames go to trace.moe — said once, before the first.
        const GrownUpsOnly(child: FrameSearchNoticeBanner()),
        // SUB-030: installs are counted — said before the first count.
        const GrownUpsOnly(child: InstallCountNoticeBanner()),
        // SUB-028: free Kinolune+ is ending.
        const GrownUpsOnly(child: PlusFreeEndBanner()),
        // SRV-021: a Kinolune server without an owner on the network.
        const GrownUpsOnly(child: ServerFoundBanner()),
        // BUG-072: another device of the user's is on the LAN.
        const GrownUpsOnly(child: HomeFamilyBanner()),
        ValueListenableBuilder<List<ContinueEntry>>(
          key: const ValueKey('home-continue'),
          valueListenable: _continue,
          builder: (context, cw, _) => _ContinueRow(
            entries: first ? const [] : cw,
            onFocus: (e, f) =>
                _feature(_HeroPick(e.show ?? e.item!, resume: e), f),
          ),
        ),
        ValueListenableBuilder<List<UpNextEntry>?>(
          key: const ValueKey('home-up-next'),
          valueListenable: _next,
          builder: (context, next, _) => _UpNextRow(
            entries: first ? const [] : next ?? const [],
            onFocus: (e, f) => _feature(_HeroPick.upNext(e), f),
          ),
        ),
        // DSN-018: «Для вас сейчас», counted on this device.
        HomeForYouRow(
          key: const ValueKey('home-for-you'),
          changes: _rowsRead,
          onFocus: _featureItem,
        ),
        // One «Недавно добавленные» row of movies and shows.
        ListenableBuilder(
          key: const ValueKey('home-shelves-recent'),
          listenable: Listenable.merge([_rowsRead, ?live]),
          builder: (context, _) {
            final shelves = _recent.value;
            final recent = homeRecentlyAdded(shelves ?? const []);
            return _HomePart(
              read: shelves != null,
              // Not twice: it may be the first row of a TV.
              child:
                  recent.isEmpty ||
                      (first &&
                          _tvEntries().isEmpty &&
                          (live?.streams.isEmpty ?? true))
                  ? const SizedBox.shrink()
                  : _PosterShelf(
                      key: const ValueKey('home-shelf-recent'),
                      title: l.homeRecentlyAdded,
                      items: recent,
                      onFocus: _featureItem,
                    ),
            );
          },
        ),
        // META-034: unsure recognitions, one tap from home; under the films,
        // never the first thing a new person meets.
        const GrownUpsOnly(child: HomeReviewBanner()),
        _Watch<List<LibraryItem>>(
          key: const ValueKey('home-favorites'),
          identity: feed,
          create: () => whileSeen(context, feed.favorites),
          builder: (context, items) => (items == null || items.isEmpty)
              ? const SizedBox.shrink()
              : ValueListenableBuilder<List<LibraryItem>?>(
                  valueListenable: _starred,
                  builder: (context, all, _) => _PosterShelf(
                    key: const ValueKey('home-shelf-favorites'),
                    title: l.homeFavorites,
                    items: items,
                    onFocus: _featureItem,
                    // Elsewhere the library has the filter at hand.
                    onSeeAll: d.isTv && (all?.isNotEmpty ?? false)
                        ? _openStarred
                        : null,
                    total: all?.length,
                  ),
                ),
        ),
        // UI-083: the user's playlists and those of a media server.
        const VideoPlaylistsRow(key: ValueKey('home-playlists')),
        // SYNC-011: «Trakt: хочу посмотреть», titles of the watchlist here.
        if (Services.read(context).trakt case final trakt?)
          _Watch<List<LibraryItem>>(
            key: const ValueKey('home-trakt-watchlist'),
            identity: trakt,
            local: false,
            create: () =>
                traktWatchlistShelf(trakt, Services.read(context).library),
            builder: (context, items) => (items == null || items.isEmpty)
                ? const SizedBox.shrink()
                : _PosterShelf(
                    key: const ValueKey('home-shelf-trakt-watchlist'),
                    title: l.homeTraktWatchlist,
                    items: items,
                    onFocus: _featureItem,
                  ),
          ),
        // DSN-030: the sections as rows; «Все» opens the section.
        if (movies.isNotEmpty)
          _PosterShelf(
            key: const ValueKey('home-row-movies'),
            title: l.navMovies,
            items: movies.take(HomeFeed.rowLimit).toList(),
            total: totals.$1,
            onSeeAll: () => widget.onOpenSection?.call(1),
            onFocus: _featureItem,
          ),
        if (shows.isNotEmpty)
          _PosterShelf(
            key: const ValueKey('home-row-shows'),
            title: l.navShows,
            items: shows.take(HomeFeed.rowLimit).toList(),
            total: totals.$2,
            onSeeAll: () => widget.onOpenSection?.call(2),
            onFocus: _featureItem,
          ),
        // Smart shelves pinned to Home, then genres.
        ValueListenableBuilder<List<HomeShelf>?>(
          key: const ValueKey('home-shelves'),
          valueListenable: _shelves,
          builder: (context, shelves, _) => _HomePart(
            read: shelves != null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final s in shelves ?? const <HomeShelf>[])
                  _PosterShelf(
                    key: ValueKey('home-shelf-${s.key}'),
                    title: s.kind == HomeShelfKind.genre
                        ? genreName(l, s.name ?? '')
                        : s.name ?? '',
                    items: s.items,
                    onFocus: _featureItem,
                  ),
              ],
            ),
          ),
        ),
        // LIB-025: footage from phones and cameras, never recognized.
        const OwnVideosRow(key: ValueKey('home-own-videos-row')),
        if (albums.isNotEmpty) ...[
          MediaRow(
            key: const ValueKey('home-row-music'),
            title: l.navMusic,
            itemCount: albums.length,
            height:
                d.albumWidth +
                cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
                (d.isTv ? 12 : 6),
            onSeeAll: () => widget.onOpenSection?.call(3),
            seeAllTileWidth: d.albumWidth,
            seeAllAspect: 1,
            total: albums.length,
            itemBuilder: (context, i) => AlbumCard(
              width: d.albumWidth,
              seed: albums[i].artSeed,
              artUrl: posterOf(context, albums[i].artItem),
              title: albums[i].title,
              subtitle: albums[i].artist,
              onTap: () => playTracks(context, albums[i].tracks, 0),
              onContextMenu: (p) =>
                  showAlbumMenuOf(context, albums[i].tracks, position: p),
            ),
          ),
          SizedBox(height: d.rowGap),
        ],
        // MUS-018: audiobooks, when there are any.
        ListenableBuilder(
          listenable: books,
          builder: (context, _) => BooksRow(
            books: books.books,
            onSeeAll: () => widget.onOpenSection?.call(4),
          ),
        ),
        // BUG-337: all folders of a source and its settings are there.
        const GrownUpsOnly(child: _SourcesRow(key: ValueKey('home-sources'))),
      ],
    );
    // Phone: the profile, Downloads and network buttons float over the
    // top right corner of Home (shell); a row's header and its «Все»
    // scrolled up under them fade out instead of hiding behind them.
    // Only where buttons float over the list (the tabs layout): beside a
    // rail the fade ended at the rail's edge as a vertical seam (BUG-124).
    return NavLayout.of(context) == NavLayout.tabs
        ? _PhoneTopFade(child: list)
        : first
        ? TvTurns(child: dense ? TvDense(child: list) : list)
        : list;
  }

  List<Object> _tvEntries({bool all = false}) =>
      tvFirstEntries(_continue.value, _next.value ?? const [], all: all);

  Future<void> _openWall(TvWallPage wall) async {
    _wallOpen.value = true;
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => wall));
    if (mounted) _wallOpen.value = false;
  }

  void _openStarred() => _openWall(
    TvWallPage(
      title: (context, n) => '${context.l10n.homeFavorites} · $n',
      changes: _starred,
      cards: (context) => tvTitleCards(context, _starred.value ?? const []),
    ),
  ).ignore();

  /// DSN-065: what the first row had no place for is there too.
  void _openStarted() => _openWall(
    TvWallPage(
      title: (context, n) => context.l10n.tvAllStarted(n),
      changes: Listenable.merge([_continue, _next]),
      cards: (context) =>
          tvFirstCards(context, _tvEntries(all: true), const []),
    ),
  ).ignore();

  Widget _tvFirst(
    BuildContext context,
    LibraryItem initial,
    HomeLiveController? live, {
    required bool dense,
  }) {
    final l = context.l10n;
    final entries = _tvEntries();
    final streams = entries.isEmpty && live != null
        ? tvLiveCards(context, live)
        : const <TvFirstCard>[];
    if (streams.isNotEmpty) {
      return TvFirstRow(
        key: const ValueKey('tv-home-first'),
        cards: streams,
        label: l.twitchLiveNow,
        allWide: true,
        dense: dense,
      );
    }
    final recent = homeRecentlyAdded(_recent.value ?? const []);
    final all = _tvEntries(all: true).length;
    return TvFirstRow(
      key: const ValueKey('tv-home-first'),
      cards: [
        ...tvFirstCards(context, entries, recent.isEmpty ? [initial] : recent),
        if (all > entries.length) tvAllStartedCard(context, all, _openStarted),
      ],
      label: entries.isEmpty ? l.homeRecentlyAdded : l.homeContinueWatching,
      dense: dense,
    );
  }

  void _featureItem(LibraryItem item, bool focused) =>
      _feature(_HeroPick(item, chosen: true), focused);

  /// The hero before anything is focused: what the user was watching last
  /// (a started title or the episode after a finished one), else the first
  /// title.
  _HeroPick _defaultPick(LibraryItem initial) {
    final next = _next.value?.firstOrNull;
    for (final e in _continue.value) {
      final item = e.item;
      if (item == null) continue;
      if (next != null && next.after.isAfter(e.updatedAt)) break;
      return _HeroPick(e.show ?? item, resume: e);
    }
    if (next != null) return _HeroPick.upNext(next);
    return _HeroPick(initial);
  }

  /// The hero's pick against the current rows: a focused title remembers
  /// only *which* title it is; its saved position always comes from the
  /// Continue row and its next episode from Up Next. So after watching more
  /// the hero resumes from the new position, a finished episode gives way to
  /// the next one, a finished movie plays from the start again, and a title
  /// focused in any row (Recently Added, Movies, a genre…) that has a
  /// saved position offers «Продолжить» (DSN-028 №1).
  _HeroPick _currentPick(LibraryItem initial) {
    final pick = _featured.value;
    if (pick == null) return _defaultPick(initial);
    final entry = _resumeFor(pick);
    final next = entry == null ? _nextFor(pick) : null;
    if (identical(entry, pick.resume) && next?.id == pick.next?.id) {
      return pick;
    }
    return _HeroPick(pick.item, resume: entry, next: next, chosen: pick.chosen);
  }

  /// The episode Up Next offers for the show of [pick].
  LibraryItem? _nextFor(_HeroPick pick) {
    for (final e in _next.value ?? const <UpNextEntry>[]) {
      if (e.show.id == pick.item.id) return _HeroPick.upNext(e).next;
    }
    return null;
  }

  /// The fresh Continue entry of [pick]: the same entry if it is still in
  /// the row, else one of the same title (or of the show's episode).
  ContinueEntry? _resumeFor(_HeroPick pick) {
    final entries = [
      for (final e in _continue.value)
        if (e.item != null) e,
    ];
    final id = pick.resume?.id;
    if (id != null) {
      for (final e in entries) {
        if (e.id == id) return e;
      }
    }
    for (final e in entries) {
      if (e.item!.id == pick.item.id || e.show?.id == pick.item.id) return e;
    }
    return null;
  }
}

/// Phone: the page fades out at the top, under the shell's floating
/// buttons (profile, Downloads, network), once the page is scrolled: a row
/// header and its «Все» link do not slide behind them half-visible. At the
/// top of the page the hero is untouched.
class _PhoneTopFade extends StatefulWidget {
  const _PhoneTopFade({required this.child});

  final Widget child;

  /// The band under the buttons (they sit 4 px below the status bar and
  /// are 48 px tall) and the ramp below it.
  static const _band = 54.0, _ramp = 26.0;

  /// Scrolled this far the fade is at full strength.
  static const _fullAt = 96.0;

  @override
  State<_PhoneTopFade> createState() => _PhoneTopFadeState();
}

class _PhoneTopFadeState extends State<_PhoneTopFade> {
  final _strength = ValueNotifier<double>(0);

  @override
  void dispose() {
    _strength.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
      _strength.value = (n.metrics.pixels / _PhoneTopFade._fullAt).clamp(
        0.0,
        1.0,
      );
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: ValueListenableBuilder<double>(
        valueListenable: _strength,
        child: widget.child,
        builder: (context, s, child) => ShaderMask(
          key: const ValueKey('home-top-fade'),
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) {
            final h = r.height <= 0 ? 1.0 : r.height;
            final a = ((top + _PhoneTopFade._band) / h).clamp(0.0, 1.0);
            final b = ((top + _PhoneTopFade._band + _PhoneTopFade._ramp) / h)
                .clamp(a, 1.0);
            final faded = KColors.onArt.withValues(alpha: 1 - s);
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [faded, faded, KColors.onArt, KColors.onArt],
              stops: [0, a, b, 1],
            ).createShader(r);
          },
          child: child,
        ),
      ),
    );
  }
}

/// Recently added movies and shows in one row, newest first.
@visibleForTesting
List<LibraryItem> homeRecentlyAdded(List<HomeShelf> shelves) {
  final items = [
    for (final s in shelves)
      if (s.kind == HomeShelfKind.recentMovies ||
          s.kind == HomeShelfKind.recentShows)
        ...s.items,
  ];
  final epoch = DateTime.fromMillisecondsSinceEpoch(0);
  // A stable sort: titles added at the same time keep their order.
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])]
    ..sort((a, b) {
      final c = (b.$2.addedAt ?? epoch).compareTo(a.$2.addedAt ?? epoch);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return [for (final (_, item) in indexed.take(HomeFeed.rowLimit)) item];
}

/// Listens to a stream made by [create] for as long as it is mounted (a new
/// one when [identity] changes), so a row can leave and re-enter the tree.
class _Watch<T> extends StatefulWidget {
  const _Watch({
    super.key,
    required this.identity,
    required this.create,
    required this.builder,
    this.local = true,
  });

  final Object identity;
  final Stream<T> Function() create;

  /// It is read from this device: the first frame waits for it.
  final bool local;
  final Widget Function(BuildContext context, T? value) builder;

  @override
  State<_Watch<T>> createState() => _WatchState<T>();
}

class _WatchState<T> extends State<_Watch<T>> with FirstFramePart {
  late Stream<T> _stream = widget.create();

  @override
  void initState() {
    super.initState();
    if (!widget.local) partRead();
  }

  @override
  void didUpdateWidget(_Watch<T> old) {
    super.didUpdateWidget(old);
    if (!identical(old.identity, widget.identity)) _stream = widget.create();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<T>(
    stream: _stream,
    builder: (context, snap) {
      if (snap.connectionState != ConnectionState.waiting) partRead();
      return widget.builder(context, snap.data);
    },
  );
}

/// A row Home reads itself ([read] once it has): the first frame waits for
/// it when it is on the screen ([FirstFramePart]).
class _HomePart extends StatefulWidget {
  const _HomePart({required this.read, required this.child});

  final bool read;
  final Widget child;

  @override
  State<_HomePart> createState() => _HomePartState();
}

class _HomePartState extends State<_HomePart> with FirstFramePart {
  @override
  Widget build(BuildContext context) {
    if (widget.read) partRead();
    return widget.child;
  }
}

double _landscapeRowHeight(KDensity d, TextScaler scaler) =>
    d.landscapeWidth * 9 / 16 +
    cardCaptionHeight(d, scaler) +
    (d.isTv ? 12 : 6);

/// The shared Continue row: movies, episodes and Twitch VODs with a type
/// badge, most recently played first. A still is sharp whole with a bar;
/// the time left is said once, under the card (DSN-033).
class _ContinueRow extends StatelessWidget {
  const _ContinueRow({required this.entries, required this.onFocus});

  final List<ContinueEntry> entries;
  final void Function(ContinueEntry entry, bool focused) onFocus;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final d = KDensity.of(context);
    final l = context.l10n;
    return Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: MediaRow(
        title: l.homeContinueWatching,
        itemCount: entries.length,
        height: _landscapeRowHeight(d, MediaQuery.textScalerOf(context)),
        itemBuilder: (context, i) {
          final e = entries[i];
          // SYNC-023: the card moves with the device that plays it now.
          return LiveProgress(
            key: ValueKey('continue-${e.id}'),
            itemId: e.progress.itemId,
            builder: (context, live) => _card(context, e, live ?? e.progress),
          );
        },
      ),
    );
  }

  Widget _card(BuildContext context, ContinueEntry e, Progress progress) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final item = e.item;
    final remaining = formatRemaining(l, progress);
    final vod = e.kind == ContinueKind.twitchVod;
    // A VOD known only by its position, or titled as its channel,
    // is «Запись Twitch»: the channel's name is on the still.
    final vodTitle = !vod
        ? null
        : (e.title.isEmpty || e.title == e.channelName)
        ? l.homeBadgeTwitchVod
        : e.title;
    return LandscapeCard(
      width: d.landscapeWidth,
      seed: e.id,
      itemId: item?.id,
      imageUrl: e.imageUrl,
      art: vod && (e.imageUrl ?? '').isEmpty ? ContinueVodArt(entry: e) : null,
      title: vodTitle ?? e.title,
      subtitle: switch (e.kind) {
        ContinueKind.episode when item != null =>
          '${episodeCode(l, item)} · $remaining',
        ContinueKind.twitchVod => continueVodCaption(context, e),
        // UI-056: the same formula as the movie page.
        ContinueKind.movie => formatMovieProgress(l, progress),
        _ => remaining,
      },
      badge: vod
          ? (e.channelName ??
                (vodTitle == l.homeBadgeTwitchVod
                    ? null
                    : l.homeBadgeTwitchVod))
          // Quiet cards (DSN-053): the caption says «S1 · E2».
          : null,
      badgeLeading: vod && e.channelName != null
          ? ContinueVodAvatar(
              key: ValueKey('continue-vod-avatar-${e.id}'),
              entry: e,
              size: d.isTv ? 26 : 20,
            )
          : null,
      progress: progress.fraction,
      remaining: watchedLeft(l, progress),
      // DSN-030: the glass preview after 3 s on a computer. On a TV the
      // picture above is the preview (DSN-053): a window over it would
      // cover the neighbours and «Подробнее».
      previewItem: d.isTv ? null : e.show ?? item,
      onDetails: item == null ? null : () => openItem(context, e.show ?? item),
      onFocus: item == null ? null : (f) => onFocus(e, f),
      onContextMenu: item == null
          ? null
          // UI-063: an episode gets its own menu (with its show).
          : (p) => showLibraryItemMenu(
              context,
              item,
              position: p,
              show: e.show,
              continueAt: e.updatedAt,
            ),
      // TWI-013: Twitch VODs play by the TWI-004 decision.
      onTap: item == null
          ? (e.kind == ContinueKind.twitchVod
                ? () => playTwitch(
                    context,
                    TwitchPlayTarget.vod(
                      e.id.replaceFirst('twitch:vod:', ''), // l10n-ignore
                      title: e.title,
                      startAt: Duration(milliseconds: progress.positionMs),
                    ),
                  )
                : null)
          : () =>
                playVideo(context, item, startPositionMs: progress.positionMs),
    );
  }
}

/// Up Next: the next episode of shows whose last episode was finished, or
/// the next title of the franchise.
class _UpNextRow extends StatelessWidget {
  const _UpNextRow({required this.entries, required this.onFocus});

  final List<UpNextEntry> entries;
  final void Function(UpNextEntry entry, bool focused) onFocus;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final d = KDensity.of(context);
    final l = context.l10n;
    return Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: MediaRow(
        title: l.homeUpNext,
        itemCount: entries.length,
        height: _landscapeRowHeight(d, MediaQuery.textScalerOf(context)),
        itemBuilder: (context, i) {
          final e = entries[i];
          return LandscapeCard(
            key: ValueKey('up-next-${e.episode.id}'),
            width: d.landscapeWidth,
            seed: e.episode.id,
            itemId: e.episode.id,
            imageUrl: e.episode.backdropUrl ?? e.show.backdropUrl,
            title: e.show.title,
            subtitle: upNextSubtitle(l, e),
            // Quiet cards (DSN-053): the caption says «S1 · E2»; that it is
            // another title of the franchise it does not say.
            badge: e.franchise ? l.homeBadgeFranchise : null,
            previewItem: d.isTv ? null : e.show,
            onDetails: () => openItem(context, e.show),
            onFocus: (f) => onFocus(e, f),
            onTap: () => playVideo(context, e.episode),
            onContextMenu: (p) => showLibraryItemMenu(
              context,
              e.episode,
              position: p,
              show: e.show,
              continueAt: e.after,
            ),
          );
        },
      ),
    );
  }
}

/// A row of 2:3 posters.
class _PosterShelf extends StatelessWidget {
  const _PosterShelf({
    super.key,
    required this.title,
    required this.items,
    required this.onFocus,
    this.onSeeAll,
    this.total,
  });

  final String title;

  /// Of all behind «Все»; [items] are the first of them.
  final int? total;
  final List<LibraryItem> items;
  final VoidCallback? onSeeAll;
  final void Function(LibraryItem item, bool focused) onFocus;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final width = TvDense.posterWidth(context);
    return Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: MediaRow(
        title: title,
        itemCount: items.length,
        height:
            width * 1.5 +
            cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
            (d.isTv ? 12 : 6),
        onSeeAll: onSeeAll,
        // TV: «Все» ends the row (no header link there).
        seeAllTileWidth: width,
        seeAllAspect: 2 / 3,
        total: total,
        itemBuilder: (context, i) => PosterCard(
          item: items[i],
          width: width,
          onFocus: (f) => onFocus(items[i], f),
          // BUG-203: the pointer chooses for the banner too; no window
          // beside the poster. UI-081: also the pointer of an iPad.
          onHighlight:
              d.isDesktop || defaultTargetPlatform == TargetPlatform.iOS
              ? (h) => onFocus(items[i], h)
              : null,
          preview: false,
          onTap: () => openItem(context, items[i]),
          // UI-012: «Исправить распознавание» right from the home screen.
          // BUG-747: it knows whether the title is watched.
          onContextMenu: (p) => searchCardMenu(context, items[i], p),
        ),
      ),
    );
  }
}

void _openSources(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const SourcesScreen()));

/// Sources: a card per source; each opens its file browser (UI-006), "see
/// all" the Sources screen.
class _SourcesRow extends StatelessWidget {
  const _SourcesRow({super.key});

  @override
  Widget build(BuildContext context) {
    final sources = Services.of(context).shownSources;
    if (sources.isEmpty) return const SizedBox.shrink();
    final d = KDensity.of(context);
    final l = context.l10n;
    final width = d.landscapeWidth;
    return MediaRow(
      title: l.homeSources,
      itemCount: sources.length,
      height:
          _SourceCard.height(d, MediaQuery.textScalerOf(context)) +
          (d.isTv ? 12 : 6),
      onSeeAll: () => _openSources(context),
      itemBuilder: (context, i) => _SourceCard(
        key: ValueKey('home-source-${sources[i].id}'),
        source: sources[i],
        width: width,
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({super.key, required this.source, required this.width});

  final MediaSource source;
  final double width;

  /// BUG-731: room for both lines with large text.
  static double height(KDensity d, TextScaler scaler) => math.max(
    d.isTv ? 64 : 72,
    scaler.scale(d.type.caption) * 1.3 +
        scaler.scale(d.type.caption2) * 1.5 +
        16,
  );

  /// The file browser of the source; the Sources screen if the source
  /// manager does not know it (yet).
  void _browse(BuildContext context) {
    final managed = Services.read(context).managedSource(source.id);
    if (managed == null) return _openSources(context);
    unawaited(openFileBrowser(context, managed));
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final type = Services.of(context).managedSource(source.id)?.type;
    final name = sourceSpokenName(context.l10n, source.name, type);
    return SizedBox(
      width: width,
      height: height(d, MediaQuery.textScalerOf(context)),
      child: KFocusable(
        onActivate: () => _browse(context),
        semanticLabel: name,
        light: false,
        builder: (context, focused) => DecoratedBox(
          decoration: BoxDecoration(
            color: KColors.bgElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: KColors.stroke),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Icon(
                  sourcePlaceIcon(type ?? SourceType.local),
                  color: KColors.textSecondary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      Text(
                        displayFilePath(
                          AppLocalizations.of(context),
                          PickedPlaylists.instance.shown(
                            playlistDisplay(source.path),
                          ),
                        ),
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
      ),
    );
  }
}

/// The cinematic hero (DSN-030, vision-v2): the artwork of what the user
/// was watching — or of the focused title — fading into the page light,
/// its title and a short line about it, and one big main action
/// («Продолжить» / «Смотреть» / «Серии») next to «Подробнее».
class _Hero extends StatelessWidget {
  const _Hero({required this.pick, required this.mainAction});

  final _HeroPick pick;

  /// The main button's focus node: the first focus on TV.
  final FocusNode mainAction;

  /// Height of the hero (with the area under the status bar or the TV
  /// menu): most of the first screen, the next row peeking below.
  static double heightOf(BuildContext context, KDensity d) {
    final screen = MediaQuery.sizeOf(context).height;
    final top = d.safeTop(context);
    final base = d.isTv
        ? screen * .74
        // DSN-053: the picture is the room; the row below still shows its
        // first card (UI-072).
        : d.isCompact(context)
        ? (screen * .6).clamp(400.0, 560.0)
        : d.isPhone
        ? (screen * .62).clamp(440.0, 680.0)
        : (screen * .69).clamp(420.0, 860.0);
    return math.max(base, top + 240);
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final l = context.l10n;
    final item = pick.item;
    final resume = pick.resume;
    final next = pick.next;
    // The backdrop runs under the status bar; the text stays below it.
    final top = d.safeTop(context);
    // The episode the main button plays, under the show's title.
    final episode = switch ((resume?.item, next)) {
      (final e?, _) when e.kind == ItemKind.episode => e,
      (_, final e?) => e,
      _ => null,
    };
    final resumeItem = resume?.item;
    final String label;
    final IconData icon;
    final VoidCallback play;
    if (resumeItem != null) {
      label = l.homeResume;
      icon = Icons.play_arrow_rounded;
      play = () => playVideo(
        context,
        resumeItem,
        startPositionMs: resume!.progress.positionMs,
      );
    } else if (next != null) {
      label = l.commonPlay;
      icon = Icons.play_arrow_rounded;
      play = () => playVideo(context, next);
    } else if (item.kind == ItemKind.show) {
      label = l.homeEpisodes;
      icon = Icons.list;
      play = () => openItem(context, item);
    } else {
      label = l.commonPlay;
      icon = Icons.play_arrow_rounded;
      // From its saved place, if it has one: a film watched again (BUG-442).
      play = () => playLibraryItem(context, item);
    }
    final compact = d.isCompact(context);
    // At least [heightOf]; taller when large text (QA-009) needs more room,
    // the text staying at the bottom over the backdrop.
    return TitleBanner(
      key: const ValueKey('home-hero'),
      item: item,
      height: heightOf(context, d),
      top: top,
      bottom: d.isTv ? 18 : (compact ? 16 : 28),
      // The phone stays as it was: nothing is chosen by pointing there.
      trailer: pick.chosen && !d.isPhone,
      onTap: d.isPhone ? null : () => openItem(context, item),
      actions: [
        // SYNC-023: it moves with the device that plays the title now.
        LiveProgress(
          itemId: resume?.progress.itemId ?? item.id,
          builder: (context, live) {
            final progress = resume == null ? null : live ?? resume.progress;
            return KButton(
              key: const ValueKey('home-hero-play'),
              label: label,
              icon: icon,
              primary: true,
              // DSN-053: the ring says how far the film was watched, the
              // second line how much is left.
              lens: true,
              progress: progress?.fraction,
              detail: progress == null ? null : formatRemaining(l, progress),
              focusNode: mainAction,
              onPressed: play,
            );
          },
        ),
        KButton(
          key: const ValueKey('home-hero-details'),
          label: l.homeDetails,
          icon: Icons.info_outline,
          tall: true,
          onPressed: () => openItem(context, item),
        ),
      ],
      child: TitleFactsBuilder(
        item: item,
        builder: (context, facts) => AnimatedSwitcher(
          duration: PaMotion.of(context).fast,
          child: Column(
            key: ValueKey(pick.key),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BannerTitle(item: item, facts: facts, large: true),
              if (episode != null) ...[
                const SizedBox(height: 4),
                Text(
                  [
                    episodeCode(l, episode),
                    if (episode.title.isNotEmpty) episode.title,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ],
              const SizedBox(height: 6),
              BannerFacts(item: item, facts: facts),
              // UI-072: on a phone two cut lines of the story cost
              // a third of a shelf; they are one tap away.
              if (item.overview != null && !compact) ...[
                const SizedBox(height: 8),
                Text(
                  item.overview!,
                  maxLines: d.isTv || d.isPhone ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge?.copyWith(color: textOnHero),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The shapes of Home while the library is read: the picture with its words,
/// then the shelves; on a TV the first row stands where it will.
class _HomeWaiting extends StatelessWidget {
  const _HomeWaiting({super.key, required this.goesOn});

  /// The first shelf is «Continue watching».
  final bool goesOn;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final dense = d.isTv && Services.of(context).tvMode.denseHome.value;
    final Widget first;
    if (d.isTv) {
      final plan = TvFirstPlan(MediaQuery.sizeOf(context), dense: dense);
      final margin = d.pageInsets.left;
      first = SizedBox(
        height: plan.height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (var i = 0; i < 8; i++)
              Positioned(
                left: margin + plan.left(i),
                top: plan.rowTop,
                width: plan.width(i),
                height: plan.rowHeight,
                child: const WaitingShape(),
              ),
            Positioned(
              left: margin,
              top: plan.captionTop,
              child: const WaitingShape(width: 210, height: 17, radius: 9),
            ),
          ],
        ),
      );
    } else {
      first = WaitingWords(
        height: _Hero.heightOf(context, d),
        bottom: d.isCompact(context) ? 16 : 28,
      );
    }
    final width = dense
        ? TvDense.posterHeight(MediaQuery.sizeOf(context).height) * 2 / 3
        : d.posterWidth;
    return WaitingPage(
      label: context.l10n.libraryWaiting,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          first,
          if (goesOn && !d.isTv)
            WaitingRow(width: d.landscapeWidth, aspect: 16 / 9),
          for (var i = 0; i < 2; i++) WaitingRow(width: width, aspect: 2 / 3),
        ],
      ),
    );
  }
}

/// A listenable that never changes (no server family).
class _NoChanges implements Listenable {
  const _NoChanges();

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}
