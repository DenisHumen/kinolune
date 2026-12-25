// SPDX-License-Identifier: MPL-2.0
//
// Channel page of the "Streams" section (TWI-013, TWI-036, research 06
// §6.3). DSN-054: the page opens with one large picture, its lamp — the
// frame of the stream while the channel is on air, its banner otherwise —
// with the name, what is on, one main action («Смотреть», or the last
// broadcast with «Продолжить») and the toggles on one piece of glass: the
// Kinolune favourite, «Фолловить» (TWI-033), the bell (TWI-009), the chat;
// recording (TWI-019, TWI-035, full) and Twitch itself are in «•••». Below is
// one row of tabs: «Главная», «Записи», «Клипы», «Расписание», «Категории»
// and «О канале» (channel/channel_tabs.dart; data in
// channel/channel_data.dart). Also the category page: live streams of the
// category (TWI-034) and VODs of the favourites where the category was on
// air (TWI-008 chapters, not the channel's current one).

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../flavor.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../shell/glass_nav_bar.dart' show BarBack;
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_service.dart';
import '../../widgets/artwork.dart';
import '../../widgets/focusable.dart';
import '../../widgets/hero_scrim.dart' show textOnHero;
import '../../widgets/liquid_tabs.dart';
import '../../widgets/settings_tiles.dart' show copyLink;
import '../detail_actions.dart';
import '../detail_sections.dart' show DetailPageBody, heroTitleStyle;
import 'channel/channel_data.dart';
import 'channel/channel_reminders.dart';
import 'channel/channel_tabs.dart';
import 'stream_parts.dart';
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
        child: DetailPageBody(
          child: ListenableBuilder(
            listenable: Listenable.merge([data, Services.of(context).twitch]),
            builder: (context, _) => _content(context, data),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, TwitchChannelData data) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final services = Services.of(context);
    final twitch = services.twitch;
    final now = services.clock();
    final page = data.page;
    final c = data.channel;
    final live = data.live;
    final fav = twitch.isFavorite(c.login);
    final screen = MediaQuery.sizeOf(context);
    final compact = d.isCompact(context);
    final last = live == null ? data.lastBroadcast : null;
    final progress = last?.progress;
    final started =
        progress != null && !progress.watched && progress.positionMs > 0;
    final notify = twitch.notifyOf(c.login);
    final archive = AppFlavor.twitchArchive && services.visibleArchive != null;

    // Without a picture the name stands near the top.
    final picture = live?.preview(1920, 1080) ?? data.bannerUrl;
    final height = picture == null
        ? d.safeTop(context) + (d.isTv ? 210 : 260)
        : d.isTv
        ? screen.height * .72
        : compact
        ? (screen.height * .62).clamp(420.0, 600.0)
        : (screen.height * (live != null ? .66 : .52)).clamp(380.0, 760.0);

    final words = live != null
        ? StreamWords(channel: c, stream: live, page: true)
        : ChannelWords(
            channel: c,
            line: Text(
              c.lastLiveAt != null
                  ? l.twitchLastLive(timeAgo(l, now, c.lastLiveAt!))
                  : l.twitchOffline,
              style: theme.bodyMedium?.copyWith(color: textOnHero),
            ),
          );

    final actions = DetailActionRow(
      primary: live != null
          ? KButton(
              key: const ValueKey('twitch-watch-live'),
              focusNode: _watchFocus,
              primary: true,
              lens: true,
              expand: compact,
              autofocus: true,
              icon: Icons.play_arrow_rounded,
              label: l.twitchWatchLive,
              onPressed: () =>
                  playTwitch(context, TwitchPlayTarget.live(c.login)),
            )
          : last != null
          ? KButton(
              key: const ValueKey('twitch-channel-home-continue'),
              focusNode: _watchFocus,
              primary: true,
              lens: true,
              expand: compact,
              progress: started ? progress.fraction : null,
              icon: last.subOnly
                  ? Icons.lock_outline_rounded
                  : Icons.play_arrow_rounded,
              label: started ? l.twitchChannelContinue : l.twitchChannelWatch,
              detail: last.title.isEmpty
                  ? l.twitchChannelLastStream
                  : last.title,
              onPressed: () => playTwitchVideo(context, last),
            )
          : null,
      round: [
        DetailRoundButton(
          key: const ValueKey('twitch-channel-favorite'),
          focusNode: _favoriteFocus,
          autofocus: live == null,
          icon: Icons.star_outline_rounded,
          selectedIcon: Icons.star_rounded,
          selected: fav,
          // TWI-033: the label says it is Kinolune's, not Twitch's.
          label: fav ? l.twitchInKinoluneFavorites : l.twitchAddFavorite,
          onPressed: () => twitch.toggleFavorite(c),
        ),
        // TWI-033: follow on Twitch (signed in only, ADR-0177).
        if (twitch.account != null) TwitchFollowButton(channel: c),
        // TWI-009: the favourite's "X is live" bell.
        if (fav)
          DetailRoundButton(
            key: const ValueKey('twitch-channel-notify'),
            icon: Icons.notifications_none_rounded,
            selectedIcon: Icons.notifications_active_rounded,
            selected: notify,
            label: notify ? l.twitchLiveNotifyOn : l.twitchLiveNotifyOff,
            onPressed: () => twitch.setNotify(c.login, !notify),
          ),
        // TWI-012: the read-only chat works without a login.
        DetailRoundButton(
          key: const ValueKey('twitch-open-chat'),
          icon: Icons.chat_bubble_outline_rounded,
          label: l.twitchChatOpen,
          onPressed: () => openTwitchChat(context, c.login),
        ),
        // TWI-035: record the broadcast on air (full builds).
        if (archive && live != null)
          TwitchRecordLiveButton(login: c.login, userId: c.userId),
        DetailMoreButton(
          key: const ValueKey('twitch-channel-more'),
          title: c.displayName,
          sections: () => [
            // TWI-019: the favourite's record rule (full builds).
            DetailMenuSection([
              if (archive && fav && c.userId != null)
                DetailMenuEntry(
                  key: const ValueKey('twitch-channel-record'),
                  icon: Icons.radio_button_checked_rounded,
                  label: l.twitchRuleButton,
                  onPick: () => openTwitchRecordRule(
                    context,
                    userId: c.userId!,
                    displayName: c.displayName,
                    categories: [
                      for (final g in data.categories) (g.id, g.name),
                    ],
                  ),
                ),
            ]),
            DetailMenuSection([
              DetailMenuEntry(
                key: const ValueKey('twitch-open-on-twitch'),
                icon: Icons.open_in_new_rounded,
                label: l.twitchOpenOnTwitch,
                onPick: () => showOpenOnTwitch(context, c.url),
              ),
              DetailMenuEntry(
                key: const ValueKey('twitch-channel-copy-link'),
                icon: Icons.link_rounded,
                label: l.twitchCopyLink,
                onPick: () => copyLink(context, c.url),
              ),
            ]),
          ],
        ),
      ],
    );

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StreamHero(
          key: const ValueKey('twitch-channel-banner'),
          picture: picture,
          seed: live != null ? 'live-${c.login}' : 'banner-${c.login}',
          bare: picture == null,
          height: height,
          top:
              d.safeTop(context) +
              (d.isTv || BarBack.maybeOf(context) != null ? 0 : 56),
          centred: compact,
          words: words,
          actions: actions,
        ),
        SizedBox(height: d.isTv ? 10 : 14),
        if (data.loaded && !page.online)
          StreamNote(
            icon: Icons.cloud_off_rounded,
            text: l.twitchCachedData,
            bottom: 16,
          ),
        ChipRow(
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
    final c = widget.category;
    return NotificationListener<ScrollNotification>(
      key: ValueKey('twitch-category-page-${c.id}'),
      onNotification: _scrollEnd.onScroll,
      child: FutureBuilder<List<TwitchVideo>>(
        future: _vods,
        builder: (context, snap) {
          final vods = snap.data ?? const <TwitchVideo>[];
          return StreamPage(
            title: c.name,
            // The cover is the lamp of the page.
            poster: twitchCover(c),
            header: _CategoryHead(category: c),
            children: [
              TwitchCategoryStreams(category: c, scrollEnd: _scrollEnd),
              // The favourites' VODs with this game (TWI-008), after the
              // live streams and only when there are some.
              if (vods.isNotEmpty) ...[
                SizedBox(height: d.rowGap),
                TwitchRowTitle(l.twitchCategoryVodsTitle),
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
                    onTap: () =>
                        playTwitchVideo(context, vods[i], gameId: c.id),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              const TwitchAttribution(),
            ],
          );
        },
      ),
    );
  }
}

/// The cover of the category, its name and «•••».
class _CategoryHead extends StatelessWidget {
  const _CategoryHead({required this.category});

  final TwitchCategory category;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final width = d.isTv ? 92.0 : (d.isPhone ? 96.0 : 128.0);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        d.safeTop(context) +
            (d.isTv || BarBack.maybeOf(context) != null ? 8 : 64),
        d.pageInsets.right,
        d.isTv ? 16 : 22,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          DecoratedBox(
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
                  child: Artwork(
                    url: twitchCover(category),
                    seed: 'category-${category.id}',
                    style: ArtStyle.poster,
                  ),
                ),
              ),
            ),
          ),
          SizedBox(width: d.isPhone ? 16 : 24),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.twitchCategoryKind,
                  style: theme.bodyMedium?.copyWith(color: textOnHero),
                ),
                const SizedBox(height: 4),
                Semantics(
                  header: true,
                  child: Text(
                    category.name,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: heroTitleStyle(context, scale: .78),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          DetailMoreButton(
            key: const ValueKey('twitch-category-more'),
            title: category.name,
            sections: () => [
              DetailMenuSection([
                DetailMenuEntry(
                  key: const ValueKey('twitch-open-on-twitch'),
                  icon: Icons.open_in_new_rounded,
                  label: l.twitchOpenOnTwitch,
                  onPick: () => showOpenOnTwitch(context, category.url),
                ),
                DetailMenuEntry(
                  key: const ValueKey('twitch-category-copy-link'),
                  icon: Icons.link_rounded,
                  label: l.twitchCopyLink,
                  onPick: () => copyLink(context, category.url),
                ),
              ]),
            ],
          ),
        ],
      ),
    );
  }
}
