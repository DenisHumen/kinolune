// SPDX-License-Identifier: MPL-2.0
//
// The "Streams" section (Twitch, TWI-013; research 06 §6.2, design 01
// §2.6). Four tabs:
// * Home — Live now, favourites with the LIVE ring, Continue, new VODs
//   with "deleted in N days", downloaded (placeholder until TWI-017),
//   Soon live from schedules, categories of the favourites;
// * Browse — the most watched categories, each with its live streams
//   (TWI-034, twitch/twitch_browse.dart);
// * Channels — favourites (sort and filter, pin) and, signed in, the
//   channels the user follows;
// * Search — channels (on air first, with viewers) and categories, recent
//   searches; without a login favourites, saved channels and "Add channel
//   <name>".
// The section is called "Streams", never after Twitch; Twitch is credited
// in text at the bottom (brand guidelines, research 06 §1.5).
// On a computer and a tablet the followed channels float on the left as a
// piece of glass with their pictures (TWI-047, twitch_followed_rail.dart);
// on a phone they are one of the lists of «Channels».
//
// DSN-054: Home opens with the frame of one stream across the page, its
// lamp; the card under the pointer or the remote takes its place there. The
// tabs and the tools of the section stand on glass over it, in the same place
// on every tab.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent, PaMotion;

import '../features/twitch/history/history_forget.dart';
import '../features/twitch/history/history_page.dart';
import '../flavor.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/app_services.dart';
import '../shell/section_active.dart';
import '../theme/kinolune_theme.dart';
import '../twitch/twitch_models.dart';
import '../twitch/twitch_service.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart' show FilterPill;
import '../widgets/k_panel.dart';
import '../widgets/liquid_tabs.dart';
import '../widgets/named_field.dart';
import '../widgets/thing_row.dart';
import '../widgets/tv_focus.dart' show TvFocus;
import 'detail_actions.dart';
import 'twitch/stream_parts.dart';
import 'twitch/twitch_archive_screens.dart';
import 'twitch/twitch_browse.dart';
import 'twitch/twitch_downloads_screen.dart';
import 'twitch/twitch_followed_rail.dart';
import 'twitch/twitch_multiview_screen.dart';
import 'twitch/twitch_play.dart';
import 'twitch/twitch_widgets.dart';
import '../widgets/format.dart';

enum TwitchTab { home, browse, channels, search }

class TwitchScreen extends StatefulWidget {
  const TwitchScreen({
    super.key,
    this.initialTab = TwitchTab.home,
    this.liveRefresh = liveRefreshEvery,
  });

  final TwitchTab initialTab;

  /// How often the live list reloads while Home is on screen (TWI-043).
  final Duration liveRefresh;

  /// Default of [liveRefresh]: Twitch renders a new preview frame every
  /// few minutes.
  static const liveRefreshEvery = Duration(minutes: 2);

  @override
  State<TwitchScreen> createState() => _TwitchScreenState();
}

class _TwitchScreenState extends State<TwitchScreen> {
  TwitchService? _twitch;
  late TwitchTab _tab = widget.initialTab;
  Future<TwitchHome>? _home;
  TwitchHome? _lastHome;
  String _signature = '';

  /// Infinite scroll of Browse (TWI-034).
  final _scrollEnd = TwitchScrollEnd();

  /// The section is the shown one (TWI-043): coming back to it reloads the
  /// live list, so previews are fresh on every open.
  bool _active = true;

  /// Bumped on every reopen: Browse starts again with fresh streams.
  int _visit = 0;

  /// Reloads Home every [TwitchScreen.liveRefresh] while it is on screen.
  Timer? _refresh;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    _refresh = Timer.periodic(widget.liveRefresh, (_) => _onTick());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = SectionActive.of(context);
    final reopened = active && !_active;
    _active = active;
    final twitch = Services.of(context).twitch;
    if (!identical(twitch, _twitch)) {
      _twitch?.removeListener(_onChange);
      _twitch = twitch..addListener(_onChange);
      _signature = _signatureOf(twitch);
      _reload(inBuild: true);
    } else if (reopened) {
      _visit++;
      _reload(inBuild: true);
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _lifecycle.dispose();
    _twitch?.removeListener(_onChange);
    _scrollEnd.dispose();
    _tabFocus.dispose();
    super.dispose();
  }

  /// Home is what the user sees: the section is shown, no page covers it
  /// and its tab is Home.
  bool get _homeOnScreen =>
      mounted &&
      _active &&
      _tab == TwitchTab.home &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  void _onTick() {
    if (_homeOnScreen &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.hidden) {
      _reload();
    }
  }

  void _onResume() {
    if (_homeOnScreen) _reload();
  }

  void _select(TwitchTab tab) {
    if (tab == _tab) return;
    setState(() => _tab = tab);
    // TWI-043: back on Home, the live list (and its previews) is fetched
    // again.
    if (tab == TwitchTab.home) _reload();
  }

  /// What the Home rows depend on: favourites and the account. Live status
  /// alone does not reload Home (it is refreshed by loading Home).
  static String _signatureOf(TwitchService t) => [
    t.account?.userId ?? '',
    for (final f in t.favorites) '${f.login}:${f.userId}:${f.pinned}',
  ].join(',');

  void _onChange() {
    final s = _signatureOf(_twitch!);
    if (s != _signature) {
      _signature = s;
      _reload();
    } else if (mounted) {
      setState(() {});
    }
  }

  /// Loads Home again; [inBuild]: called from [didChangeDependencies].
  void _reload({bool inBuild = false}) {
    final future = _twitch!.home();
    future.then((h) => _lastHome = h, onError: (_) {});
    if (inBuild) {
      _home = future;
    } else if (mounted) {
      setState(() {
        _home = future;
      });
    }
  }

  /// The followed rail is a side panel here (a computer or a tablet), not
  /// a tab (a phone). TV keeps the plain section (remote focus).
  static bool railBeside(KDensity d, Size screen) =>
      !d.isTv && !multiviewIsPhone(d.formFactor, screen);

  /// Below this width the side rail shows avatars only.
  static const railCollapseBelow = 840.0;

  /// The rail of follows (or favourites without a sign-in): the list Home
  /// already loaded, live data seeded from Home and kept by LiveStats.
  Widget _rail(TwitchService twitch, {bool forceCollapsed = false}) =>
      FutureBuilder<TwitchHome>(
        future: _home,
        builder: (context, snap) {
          final home = snap.data ?? _lastHome;
          final followed = twitch.followedChannels;
          final following = followed != null && followed.isNotEmpty;
          return TwitchFollowedRail(
            channels: _people(twitch),
            following: following,
            forceCollapsed: forceCollapsed,
            liveKnown: home?.liveKnown ?? false,
            onWidth: (w) {
              if (mounted && w != _dock) setState(() => _dock = w);
            },
            seeds: {
              for (final e in home?.favorites ?? const <TwitchFavoriteEntry>[])
                e.channel.login: ?e.live,
              for (final s in home?.live ?? const <TwitchStream>[]) s.login: s,
            },
          );
        },
      );

  /// Who is on the rail: the followed channels, else the favourites.
  static List<TwitchChannel> _people(TwitchService twitch) {
    final followed = twitch.followedChannels;
    return followed != null && followed.isNotEmpty
        ? followed
        : [for (final f in twitch.favorites) twitch.channelOf(f.login)];
  }

  /// How wide the rail is now.
  double _dock = twitchRailCollapsedWidth;

  /// Between the rail and the page.
  static const _dockGap = 16.0;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final twitch = _twitch!;
    final screen = MediaQuery.sizeOf(context);
    final beside = railBeside(d, screen) && _people(twitch).isNotEmpty;
    final content = NotificationListener<ScrollNotification>(
      onNotification: _scrollEnd.onScroll,
      child: _slivers(context, d, l, twitch),
    );
    // The page keeps its place in the tree when the rail comes or goes: the
    // first favourite added from Search must not lose the search.
    final room = beside ? _dock + _dockGap : 0.0;
    // Tab goes through the rail, then the section: a tall rail beside a
    // short title row would otherwise fall out of the reading order.
    return FocusTraversalGroup(
      policy: OrderedTraversalPolicy(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedPadding(
            duration: PaMotion.of(context).duration(twitchRailMove),
            curve: Curves.easeOutCubic,
            padding: EdgeInsetsDirectional.only(start: room),
            child: FocusTraversalOrder(
              order: const NumericFocusOrder(2),
              child: FocusTraversalGroup(
                child: DockInset(start: room, child: content),
              ),
            ),
          ),
          if (beside)
            PositionedDirectional(
              start: d.pageInsets.left,
              top: d.safeTop(context),
              bottom: d.bottomOf(context) + 20,
              child: Align(
                alignment: AlignmentDirectional.topStart,
                widthFactor: 1,
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(1),
                  child: _rail(
                    twitch,
                    forceCollapsed: screen.width < railCollapseBelow,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _slivers(
    BuildContext context,
    KDensity d,
    AppLocalizations l,
    TwitchService twitch,
  ) {
    void search() => _select(TwitchTab.search);
    final header = _Header(
      tab: _tab,
      twitch: twitch,
      onTab: _select,
      focus: _tabFocus,
    );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: d.isTv ? _entered : null,
      child: CustomScrollView(
        clipBehavior: Clip.none,
        slivers: [
          SliverToBoxAdapter(
            child: _tab != TwitchTab.home
                ? header
                : FutureBuilder<TwitchHome>(
                    future: _home,
                    builder: (context, snap) {
                      final home = snap.data ?? _lastHome;
                      if (home == null) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [header, const StreamShapes(lead: true)],
                        );
                      }
                      return _HomePage(
                        home: home,
                        header: header,
                        onSearch: search,
                      );
                    },
                  ),
          ),
          SliverToBoxAdapter(
            child: switch (_tab) {
              TwitchTab.home => const SizedBox.shrink(),
              TwitchTab.browse => TwitchBrowseTab(
                key: ValueKey<int>(_visit),
                twitch: twitch,
                scrollEnd: _scrollEnd,
              ),
              TwitchTab.channels => _ChannelsTab(
                twitch: twitch,
                onSearch: search,
              ),
              TwitchTab.search => _SearchTab(twitch: twitch),
            },
          ),
          const SliverToBoxAdapter(child: TwitchAttribution()),
          SliverToBoxAdapter(child: SizedBox(height: d.bottomOf(context) + 90)),
        ],
      ),
    );
  }

  final _tabFocus = FocusNode(debugLabel: 'twitch-tab');

  /// The remote comes down from the bar to what lies nearest under it, the
  /// tools at the far end: it begins at the chosen tab instead.
  void _entered(bool has) {
    if (!has) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final now = FocusManager.instance.primaryFocus;
      bool there(FocusNode n) =>
          n.context?.mounted == true &&
          (n.context!.findRenderObject()?.attached ?? false);
      if (!mounted || now == null || !there(now) || !there(_tabFocus)) return;
      if (now.rect.center.dy < _tabFocus.rect.bottom &&
          now.rect.left > _tabFocus.rect.right) {
        _tabFocus.requestFocus();
      }
    });
  }
}

/// The tabs of the section and, at the end, its tools: search, what was
/// saved, the account. The bar above says «Streams» already, so the page has
/// no title of its own; screen readers hear it here.
class _Header extends StatelessWidget {
  const _Header({
    required this.tab,
    required this.twitch,
    required this.onTab,
    required this.focus,
  });

  /// The chosen tab: the remote comes here from the bar above.
  final FocusNode focus;

  /// As tall as the tabs beside them.
  static double toolOf(KDensity d) => d.isTv ? 32 : (d.isPhone ? 36 : 32);

  final TwitchTab tab;
  final TwitchService twitch;
  final ValueChanged<TwitchTab> onTab;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final services = Services.of(context);
    final size = toolOf(d);
    final tools = <Widget>[
      DetailRoundButton(
        size: size,
        key: const ValueKey('twitch-tab-search'),
        // Not the sign of the bar above, which looks everywhere: this one
        // finds a channel.
        icon: Icons.person_search_rounded,
        label: l.twitchTabSearch,
        selected: tab == TwitchTab.search,
        onPressed: () => onTab(TwitchTab.search),
      ),
      // TWI-053: the conversations in the chats.
      if (services.visibleHistory != null && !d.isCompact(context))
        DetailRoundButton(
          size: size,
          key: const ValueKey('twitch-history'),
          icon: Icons.forum_outlined,
          label: l.twitchHistoryTitle,
          onPressed: () => openTwitchHistory(context),
        ),
      if (AppFlavor.twitchArchive &&
          services.twitchDownloads != null &&
          !d.isCompact(context)) ...[
        DetailRoundButton(
          size: size,
          key: const ValueKey('twitch-downloads'),
          icon: Icons.download_rounded,
          label: l.twitchDownloads,
          onPressed: () => openTwitchDownloads(context),
        ),
        // TWI-019: recordings and saved files.
        if (services.visibleArchive != null)
          DetailRoundButton(
            size: size,
            key: const ValueKey('twitch-archive'),
            icon: Icons.video_library_outlined,
            label: l.twitchArchiveTitle,
            onPressed: () => openTwitchArchive(context),
          ),
      ],
      if (_AccountButton.shown(context, twitch)) _AccountButton(twitch),
    ];
    return Semantics(
      header: true,
      label: l.navTwitch,
      explicitChildNodes: true,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          d.pageInsets.left,
          d.safeTop(context),
          d.pageInsets.right,
          d.isTv ? 14 : 18,
        ),
        child: FocusTraversalGroup(
          child: TabsAndTools(
            gap: d.isPhone ? 8 : 12,
            inset: d.isPhone ? 2 : 3,
            tools: tools,
            tabs: TabStrip(
              glass: false,
              // Like the bar of the sections: the names of a tool do not
              // grow past what lets all three be seen.
              maxScale: d.isPhone ? 1.15 : double.infinity,
              children: [
                for (final (t, label) in [
                  (TwitchTab.home, l.twitchTabHome),
                  (TwitchTab.browse, l.twitchTabBrowse),
                  (TwitchTab.channels, l.twitchTabChannels),
                ])
                  LiquidTab(
                    key: ValueKey('twitch-tab-${t.name}'),
                    label: label,
                    selected: tab == t,
                    focusNode: tab == t ? focus : null,
                    onTap: () => onTab(t),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The account of the section: the picture of who is signed in, or a plain
/// sign. Its menu has the account, and on a phone what the header has no room
/// for (the conversations, what was saved).
class _AccountButton extends StatelessWidget {
  const _AccountButton(this.twitch);

  final TwitchService twitch;

  static bool shown(BuildContext context, TwitchService twitch) =>
      twitch.account != null ||
      twitch.canSignIn ||
      _saved(context) ||
      _history(context);

  /// So are the conversations in the chats (TWI-053).
  static bool _history(BuildContext context) =>
      KDensity.of(context).isCompact(context) &&
      Services.of(context).visibleHistory != null;

  /// The saved streams are in this menu.
  static bool _saved(BuildContext context) =>
      AppFlavor.twitchArchive &&
      KDensity.of(context).isCompact(context) &&
      Services.of(context).twitchDownloads != null;

  Future<void> _menu(BuildContext context) {
    final l = context.l10n;
    final account = twitch.account;
    return showDetailMenu(
      context,
      label: account == null ? l.navTwitch : l.twitchSignedInAs(account.login),
      anchor: boxOf(context),
      sections: [
        if (_history(context) || _saved(context))
          DetailMenuSection([
            if (_history(context))
              DetailMenuEntry(
                key: const ValueKey('twitch-history'),
                icon: Icons.forum_outlined,
                label: l.twitchHistoryTitle,
                onPick: () => openTwitchHistory(context),
              ),
            if (_saved(context)) ...[
              DetailMenuEntry(
                key: const ValueKey('twitch-downloads'),
                icon: Icons.download_rounded,
                label: l.twitchDownloads,
                onPick: () => openTwitchDownloads(context),
              ),
              if (Services.of(context).visibleArchive != null)
                DetailMenuEntry(
                  key: const ValueKey('twitch-archive'),
                  icon: Icons.video_library_outlined,
                  label: l.twitchArchiveTitle,
                  onPick: () => openTwitchArchive(context),
                ),
            ],
          ]),
        DetailMenuSection(title: account == null ? null : twitch.accountName, [
          if (account != null) ...[
            // TWI-032: a new avatar or name on Twitch shows up now.
            DetailMenuEntry(
              key: const ValueKey('twitch-account-refresh'),
              icon: Icons.refresh_rounded,
              label: l.twitchAccountRefresh,
              onPick: () => unawaited(twitch.refreshAccount(force: true)),
            ),
            DetailMenuEntry(
              key: const ValueKey('twitch-account-sign-out'),
              icon: Icons.logout_rounded,
              label: l.twitchSignOut,
              onPick: () => unawaited(signOutOfTwitch(context)),
            ),
          ] else if (twitch.canSignIn)
            DetailMenuEntry(
              key: const ValueKey('twitch-menu-sign-in'),
              icon: Icons.login_rounded,
              label: l.twitchSignIn,
              onPick: () => showTwitchSignIn(context),
            ),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final account = twitch.account;
    if (account == null && !_saved(context) && !_history(context)) {
      return DetailRoundButton(
        size: _Header.toolOf(KDensity.of(context)),
        key: const ValueKey('twitch-sign-in-button'),
        icon: Icons.login_rounded,
        label: l.twitchSignIn,
        onPressed: () => showTwitchSignIn(context),
      );
    }
    final name = twitch.accountName ?? account?.login;
    return Builder(
      builder: (context) => DetailRoundButton(
        size: _Header.toolOf(KDensity.of(context)),
        key: const ValueKey('twitch-account'),
        icon: Icons.person_outline_rounded,
        label: account == null ? l.detailMenuMore : l.twitchSignedInAs(name!),
        picture: account == null
            ? null
            : TwitchAccountAvatar(
                login: account.login,
                name: name!,
                url: twitch.accountProfile?.avatarUrl,
                size: _Header.toolOf(KDensity.of(context)) - 6,
              ),
        onPressed: () => unawaited(_menu(context)),
      ),
    );
  }
}

void _openChannel(BuildContext context, TwitchChannel channel) =>
    openTwitchChannel(context, channel);

void _openCategory(BuildContext context, TwitchCategory category) =>
    openTwitchCategory(context, category);

/// Home: the lead stream across the page, then the rows.
class _HomePage extends StatefulWidget {
  const _HomePage({
    required this.home,
    required this.header,
    required this.onSearch,
  });

  final TwitchHome home;
  final Widget header;
  final VoidCallback onSearch;

  @override
  State<_HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<_HomePage> {
  /// The stream whose card was looked at last; null: the most watched.
  String? _lead;
  final _debounce = Debouncer(const Duration(milliseconds: 200));

  @override
  void dispose() {
    _debounce.dispose();
    super.dispose();
  }

  TwitchStream? get _stream {
    final live = widget.home.live;
    return live.where((s) => s.login == _lead).firstOrNull ?? live.firstOrNull;
  }

  void _look(TwitchStream s, bool on) {
    if (!on) return;
    _debounce(() {
      if (mounted && s.login != _lead) setState(() => _lead = s.login);
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final home = widget.home;
    final services = Services.of(context);
    final twitch = services.twitch;
    final now = services.clock();
    final onSearch = widget.onSearch;
    final lead = _stream;
    Widget gap(Widget child) => Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: child,
    );
    // The lead has its frame above already. A phone leaves it out; where the
    // card that is looked at takes its place, the row begins with the next
    // stream and the first one stands at its end, within reach.
    final live = home.live;
    final cards = live.length < 2
        ? live
        : d.isCompact(context)
        ? [
            for (final s in live)
              if (s.login != lead?.login) s,
          ]
        : [...live.skip(1), live.first];
    final people = home.favorites.isEmpty
        ? null
        : gap(_FavoritesRow(entries: home.favorites, onAdd: onSearch));
    // On a wide page the same people stand on the rail beside it.
    final peopleFirst = !_TwitchScreenState.railBeside(
      d,
      MediaQuery.sizeOf(context),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (lead != null)
          _LeadStream(stream: lead, live: home.live, header: widget.header)
        else ...[
          widget.header,
          _NobodyLive(home: home, onSearch: onSearch),
        ],
        if (cards.isNotEmpty)
          gap(
            MediaRow(
              key: const ValueKey('twitch-row-live'),
              title: l.twitchLiveNow,
              itemCount: cards.length,
              height: twitchRowHeight(d, MediaQuery.textScalerOf(context)),
              itemBuilder: (context, i) {
                final s = cards[i];
                return TwitchLiveCard(
                  key: ValueKey('twitch-live-${s.login}'),
                  stream: s,
                  channel: twitch.channelOf(s.login),
                  width: d.landscapeWidth,
                  onHighlight: (on) => _look(s, on),
                  onTap: () =>
                      playTwitch(context, TwitchPlayTarget.live(s.login)),
                  // TWI-033: watch, channel, favourite, follow.
                  onContextMenu: (at) =>
                      showTwitchStreamMenu(context, s, position: at),
                );
              },
            ),
          ),
        if (peopleFirst) ?people,
        if (home.favorites.isEmpty && lead != null)
          StreamNote(
            key: const ValueKey('twitch-favorites-empty'),
            text:
                '${l.twitchFavoritesEmptyTitle}. ${l.twitchFavoritesEmptyMessage}',
            action: KButton(
              label: l.twitchTabSearch,
              icon: Icons.search_rounded,
              onPressed: onSearch,
            ),
          ),
        if (home.continueVods.isNotEmpty)
          gap(
            _VodRow(
              rowKey: 'twitch-row-continue',
              title: l.twitchContinue,
              videos: home.continueVods,
              now: now,
            ),
          ),
        if (!peopleFirst) ?people,
        if (home.newVods.isNotEmpty)
          gap(
            _VodRow(
              rowKey: 'twitch-row-new',
              title: l.twitchNewVods,
              videos: home.newVods,
              now: now,
            ),
          ),
        if (home.soon.isNotEmpty)
          gap(
            MediaRow(
              key: const ValueKey('twitch-row-soon'),
              title: l.twitchSoonLive,
              itemCount: home.soon.length,
              height:
                  (d.isTv ? 74 : 80) +
                  captionGrowth(d, MediaQuery.textScalerOf(context)),
              itemBuilder: (context, i) => _UpcomingCard(
                upcoming: home.soon[i],
                now: now,
                width: d.landscapeWidth,
              ),
            ),
          ),
        // Downloads and recordings: full builds only (ADR-0011 §5).
        // ADR-0071: not at all for a kid profile (the recordings exist,
        // they are only hidden).
        if (AppFlavor.twitchArchive &&
            (services.twitchArchive == null ||
                services.visibleArchive != null)) ...[
          TwitchRowTitle(l.twitchDownloaded),
          // TWI-019: the library of recordings and downloads once the
          // queue is open (signed in, the remote config allows it).
          if (services.visibleArchive != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                d.pageInsets.left - 12,
                0,
                d.pageInsets.right - 12,
                d.rowGap,
              ),
              child: ThingRow(
                key: const ValueKey('twitch-archive-open'),
                picture: const ThingPicture(icon: Icons.video_library_outlined),
                title: l.twitchArchiveTitle,
                detail: l.twitchArchiveCard,
                trailing: const RowChevron(),
                onTap: () => openTwitchArchive(context),
              ),
            )
          else
            StreamNote(
              key: const ValueKey('twitch-downloads-later'),
              text: l.twitchDownloadedLater,
            ),
        ],
        if (home.categories.isNotEmpty) ...[
          TwitchRowTitle(l.twitchCategories),
          gap(
            Padding(
              padding: d.pageSides,
              child: FocusTraversalGroup(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in home.categories)
                      FilterPill(
                        key: ValueKey('twitch-category-${c.category.id}'),
                        label: '${c.category.name} · ${c.count}',
                        selected: false,
                        onTap: () => _openCategory(context, c.category),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The stream that lights Home: its frame, who and what, «Watch».
class _LeadStream extends StatelessWidget {
  const _LeadStream({
    required this.stream,
    required this.live,
    required this.header,
  });

  final TwitchStream stream;
  final List<TwitchStream> live;
  final Widget header;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final twitch = Services.of(context).twitch;
    final screen = MediaQuery.sizeOf(context);
    final compact = d.isCompact(context);
    final fav = twitch.isFavorite(stream.login);
    final channel = twitchChannelOfStream(twitch, stream);
    void watch() => playTwitch(context, TwitchPlayTarget.live(stream.login));
    // TWI-022: 2–4 of them at once on a desktop, a TV or a tablet.
    final several =
        live.length >= 2 &&
        !multiviewIsPhone(FormFactorScope.of(context), screen);
    // A TV shows the first shelf whole, with the names of its channels
    // (DSN-072).
    final height = d.isTv
        ? screen.height - twitchTvShelfHeight(context)
        : compact
        ? (screen.height * .62).clamp(400.0, 580.0)
        : (screen.height * .68).clamp(420.0, 860.0);
    return Stack(
      children: [
        StreamHero(
          key: const ValueKey('twitch-lead'),
          picture: stream.preview(1920, 1080),
          seed: 'live-${stream.login}',
          height: height,
          top: d.safeTop(context) + (d.isTv ? 54 : 72),
          bottom: d.isTv ? 10 : null,
          onTap: watch,
          words: AnimatedSwitcher(
            duration: PaMotion.of(context).fast,
            layoutBuilder: (now, before) => Stack(
              alignment: AlignmentDirectional.bottomStart,
              children: [...before, ?now],
            ),
            child: StreamWords(
              key: ValueKey(stream.login),
              channel: channel,
              stream: stream,
            ),
          ),
          actions: DetailActionRow(
            primary: KButton(
              key: const ValueKey('twitch-lead-watch'),
              primary: true,
              lens: true,
              expand: compact,
              icon: Icons.play_arrow_rounded,
              label: l.twitchWatchLive,
              onPressed: watch,
            ),
            round: [
              DetailRoundButton(
                key: const ValueKey('twitch-lead-channel'),
                icon: Icons.person_outline_rounded,
                label: l.twitchStreamOpenChannel,
                onPressed: () => _openChannel(context, channel),
              ),
              DetailRoundButton(
                key: const ValueKey('twitch-lead-favorite'),
                icon: Icons.star_outline_rounded,
                selectedIcon: Icons.star_rounded,
                selected: fav,
                label: fav ? l.twitchRemoveFavorite : l.twitchAddFavorite,
                onPressed: () => twitch.toggleFavorite(channel),
              ),
              if (several)
                DetailRoundButton(
                  key: const ValueKey('twitch-multiview-open'),
                  icon: Icons.grid_view_rounded,
                  label: l.twitchMultiviewOpen,
                  onPressed: () => openTwitchMultiview(context, live: live),
                ),
            ],
          ),
        ),
        header,
      ],
    );
  }
}

/// Nobody is on air, or nobody can be asked: the moon waits, one sentence
/// and one thing to do.
class _NobodyLive extends StatelessWidget {
  const _NobodyLive({required this.home, required this.onSearch});

  final TwitchHome home;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final twitch = Services.of(context).twitch;
    final nobody = home.favorites.isEmpty;
    final String title;
    final String message;
    final Widget? action;
    final find = KButton(
      label: l.twitchTabSearch,
      icon: Icons.search_rounded,
      primary: true,
      onPressed: onSearch,
    );
    if (!home.liveKnown) {
      title = l.navTwitch;
      message = twitch.canSignIn
          ? l.twitchSignInNeeded
          : l.twitchSignInUnavailable;
      action = twitch.canSignIn
          ? KButton(
              key: const ValueKey('twitch-home-sign-in'),
              label: l.twitchSignIn,
              icon: Icons.login_rounded,
              primary: true,
              onPressed: () => showTwitchSignIn(context),
            )
          // Favourites work without an account.
          : (nobody ? find : null);
    } else if (nobody) {
      title = l.twitchFavoritesEmptyTitle;
      message = l.twitchFavoritesEmptyMessage;
      action = find;
    } else {
      title = l.twitchNobodyLive;
      message = l.twitchNobodyLiveHint;
      action = null;
    }
    return Padding(
      key: ValueKey(
        !home.liveKnown
            ? 'twitch-sign-in-hint'
            : nobody
            ? 'twitch-favorites-empty'
            : 'twitch-nobody-live',
      ),
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: EmptyState(
        icon: Icons.sensors_off_outlined,
        picture: PaCrescent(size: d.isTv ? 96 : 120),
        title: title,
        message: message,
        action: action,
      ),
    );
  }
}

class _VodRow extends StatelessWidget {
  const _VodRow({
    required this.rowKey,
    required this.title,
    required this.videos,
    required this.now,
  });

  final String rowKey;
  final String title;
  final List<TwitchVideo> videos;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return MediaRow(
      key: ValueKey(rowKey),
      title: title,
      itemCount: videos.length,
      height: twitchRowHeight(d, MediaQuery.textScalerOf(context), extra: 8),
      itemBuilder: (context, i) => TwitchVodCard(
        key: ValueKey('$rowKey-${videos[i].id}'),
        video: videos[i],
        width: d.landscapeWidth,
        now: now,
        onTap: () => playTwitchVideo(context, videos[i]),
      ),
    );
  }
}

/// Favourites as round pictures: who is on air is bright and has the red
/// dot, the others step back; then "+".
class _FavoritesRow extends StatelessWidget {
  const _FavoritesRow({required this.entries, required this.onAdd});

  final List<TwitchFavoriteEntry> entries;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final size = d.isTv ? 64.0 : (d.isPhone ? 64.0 : 76.0);
    final theme = Theme.of(context);
    // Without anybody on air nobody steps back.
    final someLive = entries.any((e) => e.isLive);
    Widget tile({
      required Key key,
      required Widget avatar,
      required String label,
      required VoidCallback onTap,
    }) => SizedBox(
      width: size + 16,
      child: KFocusable(
        key: key,
        onActivate: onTap,
        radius: size,
        light: false,
        semanticLabel: label,
        // The ring goes round the picture; the name stands under it.
        centred: true,
        // «LIVE» hangs over the lower edge of the circle.
        clip: false,
        builder: (context, focused) => SizedBox(width: size, child: avatar),
        below: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: SizedBox(
            width: double.infinity,
            child: ExcludeSemantics(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall,
              ),
            ),
          ),
        ),
      ),
    );
    return MediaRow(
      key: const ValueKey('twitch-row-favorites'),
      title: l.twitchFavorites,
      itemCount: entries.length + 1,
      // The two lines of a name grow with the system text size (QA-009).
      height:
          size +
          20 +
          MediaQuery.textScalerOf(context).scale(d.type.caption2) * 3.2,
      itemBuilder: (context, i) {
        if (i == entries.length) {
          return tile(
            key: const ValueKey('twitch-favorite-add'),
            avatar: SizedBox.square(
              dimension: size,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: KColors.overlay(.08),
                ),
                child: Icon(
                  Icons.add_rounded,
                  size: size * .4,
                  color: KColors.textPrimary,
                ),
              ),
            ),
            label: l.twitchAddFavorite,
            onTap: onAdd,
          );
        }
        final e = entries[i];
        return tile(
          key: ValueKey('twitch-favorite-${e.channel.login}'),
          avatar: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.bottomCenter,
            children: [
              TwitchAvatar(
                channel: e.channel,
                size: size,
                live: e.isLive,
                dim: !e.isLive && someLive,
              ),
              if (e.favorite.pinned)
                Positioned(
                  top: 0,
                  right: 0,
                  child: Icon(
                    Icons.push_pin,
                    size: 14,
                    color: KColors.textSecondary,
                  ),
                ),
            ],
          ),
          label: e.channel.displayName,
          onTap: () => _openChannel(context, e.channel),
        );
      },
    );
  }
}

/// A scheduled broadcast: avatar, name, when, title.
class _UpcomingCard extends StatelessWidget {
  const _UpcomingCard({
    required this.upcoming,
    required this.now,
    required this.width,
  });

  final TwitchUpcoming upcoming;
  final DateTime now;
  final double width;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final s = upcoming.segment;
    final hours = s.start.difference(now).inHours.clamp(1, 9999);
    final cat = s.categoryName;
    return SizedBox(
      width: width,
      child: KFocusable(
        key: ValueKey('twitch-soon-${upcoming.channel.login}-${s.id}'),
        onActivate: () => _openChannel(context, upcoming.channel),
        light: false,
        radius: 12,
        semanticLabel: upcoming.channel.displayName,
        builder: (context, focused) => KPanel(
          padding: const EdgeInsets.all(10),
          borderRadius: BorderRadius.circular(12),
          child: Row(
            children: [
              TwitchAvatar(channel: upcoming.channel, size: 44),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${upcoming.channel.displayName} · ${l.twitchInHours(hours)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      [s.title, ?cat].join(' · '),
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
    );
  }
}

// ------------------------------------------------------------------ channels

String _sortLabel(AppLocalizations l, TwitchFavoriteSort s) => switch (s) {
  TwitchFavoriteSort.liveFirst => l.twitchSortLiveFirst,
  TwitchFavoriteSort.viewers => l.twitchSortViewers,
  TwitchFavoriteSort.name => l.twitchSortName,
  TwitchFavoriteSort.recentlyAdded => l.twitchSortRecentlyAdded,
  TwitchFavoriteSort.lastLive => l.twitchSortLastLive,
};

class _ChannelsTab extends StatefulWidget {
  const _ChannelsTab({required this.twitch, required this.onSearch});

  final TwitchService twitch;
  final VoidCallback onSearch;

  @override
  State<_ChannelsTab> createState() => _ChannelsTabState();
}

class _ChannelsTabState extends State<_ChannelsTab> {
  /// Null until the user picked a list: the followed channels when there are
  /// no favourites.
  bool? _picked;
  Future<List<TwitchFavoriteEntry>>? _followed;
  List<TwitchFavoriteEntry>? _last;

  bool get _signedIn => widget.twitch.account != null;
  bool get _following =>
      _signedIn && (_picked ?? widget.twitch.favorites.isEmpty);

  void _loadFollowing() {
    final list = widget.twitch.following().catchError(
      (_) => <TwitchFavoriteEntry>[],
    );
    list.then((v) => _last = v);
    _followed = list;
  }

  Future<void> _pickList(bool following) async {
    if (following && !_signedIn) {
      await showTwitchSignIn(context);
      if (!_signedIn) return;
    }
    if (!mounted) return;
    setState(() {
      _picked = following;
      if (following) _loadFollowing();
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final twitch = widget.twitch;
    final following = _following;
    if (following && _followed == null) _loadFollowing();
    Future<void> reload(Future<void> change) async {
      await change;
      if (following && mounted) setState(_loadFollowing);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChipRow(
          children: [
            ChoicePill<bool>(
              key: const ValueKey('twitch-channels-list'),
              name: l.twitchTabChannels,
              value: following,
              choices: [
                (
                  value: false,
                  label: l.twitchFavorites,
                  key: const ValueKey('twitch-channels-favorites'),
                ),
                if (_signedIn || twitch.canSignIn)
                  (
                    value: true,
                    label: l.twitchFollowing,
                    key: const ValueKey('twitch-channels-following'),
                  ),
              ],
              onPicked: _pickList,
            ),
            ChoicePill<TwitchFavoriteFilter>(
              key: const ValueKey('twitch-filter'),
              name: l.twitchFilterName,
              value: twitch.filter,
              choices: [
                for (final (f, label) in [
                  (TwitchFavoriteFilter.all, l.twitchFilterAll),
                  (TwitchFavoriteFilter.live, l.twitchFilterLive),
                  (TwitchFavoriteFilter.offline, l.twitchFilterOffline),
                ])
                  (
                    value: f,
                    label: label,
                    key: ValueKey('twitch-filter-${f.name}'),
                  ),
              ],
              onPicked: (f) => reload(twitch.setFilter(f)),
            ),
            ChoicePill<TwitchFavoriteSort>(
              key: const ValueKey('twitch-sort'),
              name: l.twitchSort,
              icon: Icons.swap_vert_rounded,
              value: twitch.sort,
              choices: [
                for (final s in TwitchFavoriteSort.values)
                  (
                    value: s,
                    label: _sortLabel(l, s),
                    key: ValueKey('twitch-sort-${s.name}'),
                  ),
              ],
              onPicked: (s) => reload(twitch.setSort(s)),
            ),
          ],
        ),
        if (following)
          FutureBuilder<List<TwitchFavoriteEntry>>(
            future: _followed,
            builder: (context, snap) {
              final list = snap.data ?? _last;
              return list == null
                  ? const RowShapes()
                  : _ChannelList(entries: list, favorites: false);
            },
          )
        else if (twitch.favorites.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: d.rowGap),
            child: EmptyState(
              icon: Icons.star_outline_rounded,
              picture: PaCrescent(size: d.isTv ? 96 : 120),
              title: l.twitchFavoritesEmptyTitle,
              message: l.twitchFavoritesEmptyMessage,
              action: KButton(
                label: l.twitchTabSearch,
                icon: Icons.search_rounded,
                primary: true,
                onPressed: widget.onSearch,
              ),
            ),
          )
        else
          _ChannelList(entries: twitch.favoriteEntries(), favorites: true),
      ],
    );
  }
}

class _ChannelList extends StatelessWidget {
  const _ChannelList({required this.entries, required this.favorites});

  final List<TwitchFavoriteEntry> entries;
  final bool favorites;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return StreamNote(text: context.l10n.twitchChannelsNone);
    }
    final some = entries.any((e) => e.isLive);
    return FocusTraversalGroup(
      child: ChannelColumns(
        children: [
          for (final e in entries)
            ChannelTile(
              key: ValueKey('twitch-channel-${e.channel.login}'),
              channel: e.channel,
              live: e.live,
              dim: some && !e.isLive,
              showWatch: true,
              pinned: favorites ? e.favorite.pinned : null,
            ),
        ],
      ),
    );
  }
}

/// Rows of channels: one column, two where the page is wide.
class ChannelColumns extends StatelessWidget {
  const ChannelColumns({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final side = d.pageInsets.left - 12;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: side),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth < 980) return Column(children: children);
          const gap = 28.0;
          final width = (box.maxWidth - gap) / 2;
          return Wrap(
            spacing: gap,
            children: [
              for (final c in children) SizedBox(width: width, child: c),
            ],
          );
        },
      ),
    );
  }
}

/// A channel in a list: its picture (bright with the red dot on air), the
/// name, what is on or when it was last; «Watch», the pin and the star stand
/// beside the row.
class ChannelTile extends StatelessWidget {
  const ChannelTile({
    super.key,
    required this.channel,
    this.live,
    this.pinned,
    this.onOpened,
    this.showWatch = false,
    this.dim = false,
  });

  final TwitchChannel channel;
  final TwitchStream? live;

  /// Shows the pin toggle (favourites list).
  final bool? pinned;

  /// Called when the tile opens the channel or the stream (search: the
  /// query goes to the recent searches).
  final VoidCallback? onOpened;

  /// A "Watch live" button while the channel is live (TWI-034).
  final bool showWatch;

  /// Off air among others who are on.
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final services = Services.of(context);
    final twitch = services.twitch;
    final fav = twitch.isFavorite(channel.login);
    final s = live;
    final last = channel.lastLiveAt;
    final status = s != null
        ? [
            compactCount(context, s.viewers),
            ?s.gameName,
            // A phone has no width for it beside three buttons.
            if (s.title.isNotEmpty && !d.isCompact(context)) s.title,
          ].join(' · ')
        : channel.userId == null
        ? l.twitchNotResolved
        : last != null
        ? l.twitchLastLive(timeAgo(l, services.clock(), last))
        : l.twitchOffline;
    return ThingRow(
      picture: TwitchAvatar(
        channel: channel,
        size: d.isTv ? 44 : 46,
        live: s != null,
        dim: dim,
      ),
      title: channel.displayName,
      detail: status,
      detailLines: d.isCompact(context) ? 2 : 1,
      semanticLabel: s == null
          ? channel.displayName
          : '${channel.displayName}, ${l.twitchFilterLive}',
      onTap: () {
        onOpened?.call();
        _openChannel(context, channel);
      },
      actions: [
        if (showWatch && s != null)
          RowButton(
            key: ValueKey('twitch-search-watch-${channel.login}'),
            icon: Icons.play_arrow_rounded,
            label: l.twitchWatchLive,
            filled: true,
            onPressed: () {
              onOpened?.call();
              playTwitch(context, TwitchPlayTarget.live(channel.login));
            },
          ),
        if (pinned case final on?)
          RowButton(
            key: ValueKey('twitch-pin-${channel.login}'),
            icon: on ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            label: on ? l.twitchUnpin : l.twitchPin,
            onPressed: () => twitch.setPinned(channel.login, !on),
          ),
        RowButton(
          key: ValueKey('twitch-star-${channel.login}'),
          icon: fav ? Icons.star_rounded : Icons.star_outline_rounded,
          label: fav ? l.twitchRemoveFavorite : l.twitchAddFavorite,
          onPressed: () => twitch.toggleFavorite(channel),
        ),
      ],
    );
  }
}

// -------------------------------------------------------------------- search

class _SearchTab extends StatefulWidget {
  const _SearchTab({required this.twitch});

  final TwitchService twitch;

  @override
  State<_SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<_SearchTab> {
  final _controller = TextEditingController();
  final _debounce = Debouncer(const Duration(milliseconds: 250));
  Future<TwitchSearchResults>? _results;
  final _field = FocusNode(debugLabel: 'twitch-search');
  final _add = FocusNode(debugLabel: 'twitch-add');

  /// The field is as wide as the page: what lies under its middle is the
  /// second button, «Add» comes first (BUG-823).
  KeyEventResult _down(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent ||
        e.logicalKey != LogicalKeyboardKey.arrowDown ||
        _add.context == null) {
      return KeyEventResult.ignored;
    }
    TvFocus.toRow(_add, TraversalDirection.down);
    return KeyEventResult.handled;
  }

  @override
  void initState() {
    super.initState();
    // Whoever pressed «Search» is going to type: the focus was left on the
    // button, or went to whatever was beside it (BUG-822).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final d = KDensity.of(context);
      if (d.isTv || d.formFactor == FormFactor.desktop) _field.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce.dispose();
    _field.dispose();
    _add.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// The last answer, shown while the next one loads (no flicker while
  /// typing).
  TwitchSearchResults? _last;

  void _search(String q) {
    final results = widget.twitch.search(q);
    results.then((r) => _last = r, onError: (_) {});
    setState(() {
      _results = q.trim().isEmpty ? null : results;
      if (q.trim().isEmpty) _last = null;
    });
  }

  /// Enter, or a result opened: the query goes to the recent searches.
  void _remember() => unawaited(widget.twitch.rememberSearch(_controller.text));

  void _useRecent(String q) {
    _controller.text = q;
    _controller.selection = TextSelection.collapsed(offset: q.length);
    _search(q);
  }

  Widget _recent(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final recent = widget.twitch.recentSearches;
    if (recent.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('twitch-search-recent'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(right: d.pageInsets.right - 8),
          child: Row(
            children: [
              Expanded(child: TwitchRowTitle(l.twitchSearchRecent)),
              RowButton(
                key: const ValueKey('twitch-search-recent-clear'),
                icon: Icons.close_rounded,
                label: l.commonClear,
                onPressed: widget.twitch.clearRecentSearches,
              ),
            ],
          ),
        ),
        Padding(
          padding: d.pageSides,
          child: FocusTraversalGroup(
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final q in recent)
                  FilterPill(
                    key: ValueKey('twitch-search-recent-$q'),
                    label: q,
                    icon: Icons.history,
                    selected: false,
                    onTap: () => _useRecent(q),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: d.pageSides,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                includeSemantics: false,
                onKeyEvent: d.isTv ? _down : null,
                child: NamedField(
                  name: l.twitchSearchHint,
                  controller: _controller,
                  child: TextField(
                    autocorrect: false,
                    key: const ValueKey('twitch-search-field'),
                    controller: _controller,
                    focusNode: _field,
                    autofocus: !d.isPhone,
                    textInputAction: TextInputAction.search,
                    decoration: searchDecoration(
                      hintText: l.twitchSearchHint,
                      prefixIcon: const Icon(Icons.search_rounded),
                    ),
                    onChanged: (q) => _debounce(() => _search(q)),
                    onSubmitted: (q) {
                      _search(q);
                      _remember();
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (widget.twitch.account == null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              0,
              d.pageInsets.right,
              12,
            ),
            child: Text(
              l.twitchSearchOffline,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: KColors.textSecondary,
              ),
            ),
          ),
        if (_results == null) _recent(context),
        FutureBuilder<TwitchSearchResults>(
          future: _results,
          builder: (context, snap) {
            final r = _results == null ? null : (snap.data ?? _last);
            if (r == null) return const SizedBox.shrink();
            final add = r.addByName;
            if (r.channels.isEmpty && r.categories.isEmpty && add == null) {
              return StreamNote(text: l.twitchSearchEmpty);
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (add != null)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      d.pageInsets.left,
                      4,
                      d.pageInsets.right,
                      4,
                    ),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        KButton(
                          key: const ValueKey('twitch-add-by-name'),
                          focusNode: _add,
                          label: l.twitchAddChannel(add),
                          icon: Icons.star_outline_rounded,
                          onPressed: () async {
                            await widget.twitch.addFavoriteByName(add);
                            _search(_controller.text);
                          },
                        ),
                        // TWI-012: open the channel's chat by name.
                        KButton(
                          key: const ValueKey('twitch-search-chat'),
                          label: l.twitchChatOpen,
                          icon: Icons.chat_bubble_outline_rounded,
                          onPressed: () => openTwitchChat(context, add),
                        ),
                      ],
                    ),
                  ),
                if (r.channels.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  TwitchRowTitle(l.twitchSearchChannels),
                  // On air first, most viewers first (TWI-034).
                  FocusTraversalGroup(
                    child: ChannelColumns(
                      children: [
                        for (final c in r.channels)
                          ChannelTile(
                            key: ValueKey('twitch-result-${c.login}'),
                            channel: c,
                            live: widget.twitch.liveOf(c),
                            onOpened: _remember,
                            showWatch: true,
                          ),
                      ],
                    ),
                  ),
                ],
                if (r.categories.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  MediaRow(
                    key: const ValueKey('twitch-result-categories'),
                    title: l.twitchSearchCategories,
                    itemCount: r.categories.length,
                    height:
                        d.posterWidth * 4 / 3 +
                        cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
                        (d.isTv ? 13 : 8),
                    itemBuilder: (context, i) {
                      final c = r.categories[i];
                      return TwitchCategoryCard(
                        key: ValueKey('twitch-result-category-${c.id}'),
                        category: c,
                        width: d.posterWidth,
                        onTap: () {
                          _remember();
                          _openCategory(context, c);
                        },
                      );
                    },
                  ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }
}

/// `Sun 15 Nov, 16:00` in the UI language.
String formatScheduleTime(BuildContext context, DateTime t) {
  final tag = Localizations.localeOf(context).toLanguageTag();
  return '${DateFormat.MMMEd(tag).format(t)}, ${clockTime(tag, t)}';
}
