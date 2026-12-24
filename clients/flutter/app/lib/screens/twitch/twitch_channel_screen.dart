// SPDX-License-Identifier: MPL-2.0
//
// Channel page of the "Streams" section (TWI-013, TWI-036, research 06
// §6.3): like the Twitch app. The header has the banner, the avatar with
// the LIVE ring, the status with viewers, «Смотреть», the Kinolune
// favourite, «Фолловить» (TWI-033), the bell (TWI-009), the record rule and
// «Записать» (TWI-019, TWI-035, full), «Чат» and «Открыть на Twitch». Below
// are the tabs «Главная», «Записи», «Клипы», «Расписание», «Категории» and
// «О канале» (channel/channel_tabs.dart; data in channel/channel_data.dart).
// The page opens on «Главная». Also the category page: live streams of the
// category (TWI-034) and VODs of the favourites where the category was on
// air (TWI-008 chapters, not the channel's current one).

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../flavor.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_service.dart';
import '../../widgets/artwork.dart';
import '../../widgets/cards.dart';
import '../../widgets/focusable.dart';
import '../../widgets/liquid_tabs.dart';
import 'channel/channel_data.dart';
import 'channel/channel_reminders.dart';
import 'channel/channel_tabs.dart';
import 'twitch_archive_screens.dart';
import 'twitch_browse.dart';
import 'twitch_follow.dart';
import 'twitch_play.dart';
import 'twitch_record_live.dart';
import 'twitch_widgets.dart';

String _tabLabel(AppLocalizations l, TwitchChannelTab tab) => switch (tab) {
  TwitchChannelTab.home => l.twitchChannelTabHome,
  TwitchChannelTab.videos => l.twitchTabVods,
  TwitchChannelTab.clips => l.twitchTabClips,
  TwitchChannelTab.schedule => l.twitchTabSchedule,
  TwitchChannelTab.categories => l.twitchChannelTabCategories,
  TwitchChannelTab.about => l.twitchTabAbout,
};

class TwitchChannelScreen extends StatefulWidget {
  const TwitchChannelScreen({
    super.key,
    required this.channel,
    this.initialTab = TwitchChannelTab.home,
  });

  final TwitchChannel channel;
  final TwitchChannelTab initialTab;

  @override
  State<TwitchChannelScreen> createState() => _TwitchChannelScreenState();
}

class _TwitchChannelScreenState extends State<TwitchChannelScreen> {
  TwitchChannelData? _data;
  TwitchReminders? _reminders;
  late TwitchChannelTab _tab = widget.initialTab;

  /// The page opens with the favourite focused (nothing is known yet);
  /// when the channel turns out live, «Смотреть» takes the focus, unless
  /// the user moved it meanwhile (a TV remote starts on «Смотреть»).
  final _favoriteFocus = FocusNode(debugLabel: 'twitch-channel-favorite');
  final _watchFocus = FocusNode(debugLabel: 'twitch-watch-live');
  var _liveSeen = false;

  void _onData() {
    if (_liveSeen || _data?.live == null) return;
    _liveSeen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _favoriteFocus.hasPrimaryFocus) {
        _watchFocus.requestFocus();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_data != null) return;
    final services = Services.of(context);
    final data = TwitchChannelData(
      twitch: services.twitch,
      channel: widget.channel,
    );
    _data = data;
    data.addListener(_onData);
    unawaited(data.load());
    _reminders = channelReminders(context);
  }

  @override
  void dispose() {
    _data?.removeListener(_onData);
    _favoriteFocus.dispose();
    _watchFocus.dispose();
    _data?.dispose();
    _reminders?.dispose();
    super.dispose();
  }

  void _setTab(TwitchChannelTab tab) => setState(() => _tab = tab);

  @override
  Widget build(BuildContext context) {
    final data = _data!;
    return Scaffold(
      key: ValueKey('twitch-channel-page-${widget.channel.login}'),
      // A scope of its own: the remote's arrows stay on this page and do
      // not wander to the section under it at the page's edges.
      body: FocusScope(
        child: ListenableBuilder(
          listenable: Listenable.merge([data, Services.of(context).twitch]),
          builder: (context, _) => _content(context, data),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, TwitchChannelData data) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final services = Services.of(context);
    final twitch = services.twitch;
    final now = services.clock();
    final page = data.page;
    final c = data.channel;
    final live = data.live;
    final fav = twitch.isFavorite(c.login);
    final width = MediaQuery.sizeOf(context).width;
    final bannerH = data.noBanner
        // Room for «Back» only.
        ? d.safeTop(context) + (d.isTv ? 24 : 64)
        // Whole points: the shade leaves half a line of the picture bare.
        : (width * (d.isPhone ? .42 : .22)).clamp(120.0, 320.0).floorToDouble();
    final avatar = d.isPhone ? 76.0 : (d.isTv ? 84.0 : 104.0);
    final last = c.lastLiveAt;
    final status = live != null
        ? [
            l.twitchChannelViewers(
              live.viewers,
              exactCount(context, live.viewers),
            ),
            live.title,
            ?live.gameName,
          ].join(' · ')
        : last != null
        ? l.twitchLastLive(timeAgo(l, now, last))
        : l.twitchOffline;

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AnimatedContainer(
          key: const ValueKey('twitch-channel-banner'),
          duration: PaMotion.of(context).normal,
          height: bannerH,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // DSN-030: the banner fades into the page light, no seam.
              if (data.bannerUrl case final banner?)
                ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (r) => LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, .45, 1],
                    colors: [
                      KColors.onArt,
                      KColors.onArt.withValues(alpha: .9),
                      KColors.onArt.withValues(alpha: 0),
                    ],
                  ).createShader(r),
                  child: Artwork(
                    url: banner,
                    seed: 'banner-${c.login}',
                    style: ArtStyle.backdrop,
                  ),
                ),
              if (Navigator.of(context).canPop() && !d.isTv)
                SafeArea(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: IconButton(
                        tooltip: l.commonBack,
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const BackButtonIcon(),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            0,
            d.pageInsets.right,
            12,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              TwitchAvatar(channel: c, size: avatar, live: live != null),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            c.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.headlineMedium,
                          ),
                        ),
                        if (live != null) ...[
                          const SizedBox(width: 8),
                          const LiveBadge(),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      status,
                      key: const ValueKey('twitch-channel-status'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
          child: FocusTraversalGroup(
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                if (live != null)
                  KButton(
                    key: const ValueKey('twitch-watch-live'),
                    focusNode: _watchFocus,
                    primary: true,
                    autofocus: true,
                    icon: Icons.play_arrow_rounded,
                    label: l.twitchWatchLive,
                    onPressed: () =>
                        playTwitch(context, TwitchPlayTarget.live(c.login)),
                  ),
                KButton(
                  key: const ValueKey('twitch-channel-favorite'),
                  focusNode: _favoriteFocus,
                  autofocus: live == null,
                  icon: fav ? Icons.star_rounded : Icons.star_outline_rounded,
                  // TWI-033: the label says it is Kinolune's, not Twitch's.
                  label: fav
                      ? l.twitchInKinoluneFavorites
                      : l.twitchAddFavorite,
                  onPressed: () => twitch.toggleFavorite(c),
                ),
                // TWI-033: follow on Twitch (signed in only, ADR-0177).
                if (twitch.account != null) TwitchFollowButton(channel: c),
                // TWI-009: the favourite's "X is live" bell.
                if (fav)
                  KButton(
                    key: const ValueKey('twitch-channel-notify'),
                    icon: twitch.notifyOf(c.login)
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_off_outlined,
                    label: twitch.notifyOf(c.login)
                        ? l.twitchLiveNotifyOn
                        : l.twitchLiveNotifyOff,
                    onPressed: () =>
                        twitch.setNotify(c.login, !twitch.notifyOf(c.login)),
                  ),
                // TWI-019: the favourite's record rule (full builds).
                if (AppFlavor.twitchArchive &&
                    fav &&
                    c.userId != null &&
                    services.visibleArchive != null)
                  KButton(
                    key: const ValueKey('twitch-channel-record'),
                    icon: Icons.radio_button_checked,
                    label: l.twitchRuleButton,
                    onPressed: () => openTwitchRecordRule(
                      context,
                      userId: c.userId!,
                      displayName: c.displayName,
                      categories: [
                        for (final g in data.categories) (g.id, g.name),
                      ],
                    ),
                  ),
                // TWI-035: record the broadcast on air (full builds).
                if (AppFlavor.twitchArchive &&
                    live != null &&
                    services.visibleArchive != null)
                  TwitchRecordLiveButton(
                    login: c.login,
                    userId: c.userId,
                    onDark: false,
                  ),
                // TWI-012: the read-only chat works without a login.
                KButton(
                  key: const ValueKey('twitch-open-chat'),
                  icon: Icons.chat_bubble_outline,
                  label: l.twitchChatOpen,
                  onPressed: () => openTwitchChat(context, c.login),
                ),
                KButton(
                  key: const ValueKey('twitch-open-on-twitch'),
                  icon: Icons.open_in_new,
                  label: l.twitchOpenOnTwitch,
                  onPressed: () => showOpenOnTwitch(context, c.url),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: d.isTv ? 14 : 18),
        if (data.loaded && !page.online)
          TwitchInfoCard(
            icon: Icons.cloud_off_outlined,
            text: l.twitchCachedData,
          ),
        ChannelPills(
          children: [
            LiquidTabs(
              children: [
                for (final tab in TwitchChannelTab.values)
                  LiquidTab(
                    key: ValueKey('twitch-channel-tab-${tab.name}'),
                    label: _tabLabel(l, tab),
                    selected: _tab == tab,
                    onTap: () => _setTab(tab),
                  ),
              ],
            ),
          ],
        ),
      ],
    );

    final reminders = _reminders!;
    final Widget body = switch (_tab) {
      TwitchChannelTab.home => ChannelHomeTab(
        data: data,
        reminders: reminders,
        onTab: _setTab,
      ),
      TwitchChannelTab.videos => ChannelVideosTab(data: data),
      TwitchChannelTab.clips => ChannelClipsTab(data: data),
      TwitchChannelTab.schedule => ChannelScheduleTab(
        data: data,
        reminders: reminders,
      ),
      TwitchChannelTab.categories => ChannelCategoriesTab(
        data: data,
        onPick: (gameId) {
          data.setGame(gameId);
          _setTab(TwitchChannelTab.videos);
        },
      ),
      TwitchChannelTab.about => ChannelAboutTab(data: data),
    };

    return ListView(
      padding: EdgeInsets.only(bottom: d.bottomOf(context) + 24),
      children: [
        header,
        KeyedSubtree(
          key: ValueKey('twitch-channel-body-${_tab.name}'),
          child: body,
        ),
        const SizedBox(height: 16),
        const TwitchAttribution(),
      ],
    );
  }
}

/// The category page: live streams now, most viewers first, in the chosen
/// broadcast language (TWI-034), then the VODs of the favourites where the
/// category was on air (TWI-008 chapters).
class TwitchCategoryScreen extends StatefulWidget {
  const TwitchCategoryScreen({super.key, required this.category});

  final TwitchCategory category;

  @override
  State<TwitchCategoryScreen> createState() => _TwitchCategoryScreenState();
}

class _TwitchCategoryScreenState extends State<TwitchCategoryScreen> {
  Future<List<TwitchVideo>>? _vods;
  final _scrollEnd = TwitchScrollEnd();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _vods ??= Services.of(context).twitch.categoryVideos(widget.category);
  }

  @override
  void dispose() {
    _scrollEnd.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final services = Services.of(context);
    final now = services.clock();
    return Scaffold(
      key: ValueKey('twitch-category-page-${widget.category.id}'),
      body: NotificationListener<ScrollNotification>(
        onNotification: _scrollEnd.onScroll,
        child: FutureBuilder<List<TwitchVideo>>(
          future: _vods,
          builder: (context, snap) {
            final vods = snap.data ?? const <TwitchVideo>[];
            return ListView(
              padding: EdgeInsets.only(bottom: d.bottomOf(context) + 24),
              children: [
                PageTitle(
                  widget.category.name,
                  trailing: KButton(
                    icon: Icons.open_in_new,
                    label: l.twitchOpenOnTwitch,
                    onPressed: () =>
                        showOpenOnTwitch(context, widget.category.url),
                  ),
                ),
                if (Navigator.of(context).canPop() && !d.isTv)
                  Padding(
                    padding: EdgeInsets.only(left: d.pageInsets.left - 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const BackButtonIcon(),
                        label: Text(l.commonBack),
                      ),
                    ),
                  ),
                TwitchCategoryStreams(
                  category: widget.category,
                  scrollEnd: _scrollEnd,
                ),
                // The favourites' VODs with this game (TWI-008), after the
                // live streams and only when there are some.
                if (vods.isNotEmpty) ...[
                  SizedBox(height: d.rowGap),
                  TwitchRowTitle(l.twitchCategoryVodsTitle),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      d.pageInsets.left,
                      0,
                      d.pageInsets.right,
                      12,
                    ),
                    child: Text(
                      l.twitchCategoryVodsHint,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  channelGrid(
                    context,
                    vods.length,
                    extra: 8,
                    (i) => TwitchVodCard(
                      key: ValueKey('twitch-category-vod-${vods[i].id}'),
                      video: vods[i],
                      width: double.infinity,
                      now: now,
                      // TWI-027: the part of the playthrough of this game.
                      onTap: () => playTwitchVideo(
                        context,
                        vods[i],
                        gameId: widget.category.id,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                const TwitchAttribution(),
              ],
            );
          },
        ),
      ),
    );
  }
}
