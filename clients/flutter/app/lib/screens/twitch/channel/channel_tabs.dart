// SPDX-License-Identifier: MPL-2.0
//
// The tabs of the channel page (TWI-036), like the Twitch app's:
// «Главная» (live now with its frame, or the last broadcast with
// «Продолжить»; the next scheduled stream with «Напомнить»; the best clips
// of the week; recent broadcasts), «Записи» (broadcasts, highlights,
// uploads; newest or popular; by category), «Клипы» (24 hours, 7 days,
// 30 days, all time; played in the app), «Расписание» (with «Напомнить»),
// «Категории» (games from the chapters; a game filters «Записи») and «О
// канале» (description and its links, followers, partner or affiliate,
// panels on Twitch until TWI-037). Every control is a focusable widget, so
// a TV remote walks the page (pills row by row, then the cards).

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_services.dart';
import '../../../services/external_links.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_backend.dart';
import '../../../twitch/twitch_models.dart';
import '../../../twitch/twitch_service.dart';
import '../../../widgets/artwork.dart';
import '../../../widgets/cards.dart';
import '../../../widgets/focusable.dart';
import '../../library_grid_screen.dart' show FilterPill;
import '../../twitch_screen.dart' show formatScheduleTime;
import '../twitch_play.dart';
import '../twitch_widgets.dart';
import 'channel_data.dart';
import 'channel_reminders.dart';
import 'clip_player.dart';

/// `128 904` in the UI language.
String exactCount(BuildContext context, int n) =>
    NumberFormat.decimalPattern(Localizations.localeOf(context).toLanguageTag())
        .format(n);

/// A row of pills that scrolls sideways; one focus group for a remote.
class ChannelPills extends StatelessWidget {
  const ChannelPills({super.key, required this.children, this.bottom});

  final List<Widget> children;
  final double? bottom;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: bottom ?? (d.isTv ? 10 : 14)),
      child: FocusTraversalGroup(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
          child: Row(
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A grid of 16:9 cards with page insets.
Widget channelGrid(
  BuildContext context,
  int count,
  Widget Function(int i) item, {
  double extra = 0,
}) {
  final d = KDensity.of(context);
  return Padding(
    padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
    child: FocusTraversalGroup(
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        clipBehavior: Clip.none,
        gridDelegate: CardGridDelegate(
          minItemWidth: d.landscapeWidth,
          crossSpacing: d.gap,
          mainSpacing: d.gap,
          artAspect: 9 / 16,
          extraHeight:
              cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
              8 +
              extra,
        ),
        itemCount: count,
        itemBuilder: (_, i) => item(i),
      ),
    ),
  );
}

Widget _empty(BuildContext context, {required bool loading, String? text}) =>
    Padding(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: loading
            ? const CircularProgressIndicator()
            : Text(
                text ?? '',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
      ),
    );

// ------------------------------------------------------------------- home

class ChannelHomeTab extends StatelessWidget {
  const ChannelHomeTab({
    super.key,
    required this.data,
    required this.reminders,
    required this.onTab,
  });

  final TwitchChannelData data;
  final TwitchReminders reminders;

  /// «Все записи» / «Все клипы» switch the tab.
  final ValueChanged<TwitchChannelTab> onTab;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final now = Services.of(context).clock();
    final live = data.live;
    final last = live == null ? data.lastBroadcast : null;
    final next = data.nextSegment;
    final clips = data.weekClips;
    final recent = [
      for (final v in data.page.vods)
        if (v.id != last?.id) v,
    ];
    final scaler = MediaQuery.textScalerOf(context);
    Widget gap(Widget child) => Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: child,
    );
    if (!data.loaded) return _empty(context, loading: true);
    final children = <Widget>[
      if (live != null)
        gap(_LiveHero(channel: data.channel, stream: live, now: now))
      else if (last != null)
        gap(_LastBroadcastHero(video: last, now: now)),
      if (next != null)
        gap(
          Padding(
            padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.twitchChannelNextStream,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                SizedBox(height: d.isTv ? 6 : 10),
                ScheduleTile(
                  key: const ValueKey('twitch-channel-home-next'),
                  channel: data.channel,
                  segment: next,
                  reminders: reminders,
                ),
              ],
            ),
          ),
        ),
      if (clips != null && clips.isNotEmpty)
        gap(
          MediaRow(
            key: const ValueKey('twitch-channel-home-clips'),
            title: l.twitchChannelWeekClips,
            itemCount: clips.length,
            height: twitchRowHeight(d, scaler),
            onSeeAll: () => onTab(TwitchChannelTab.clips),
            itemBuilder: (context, i) => TwitchClipCard(
              key: ValueKey('twitch-home-clip-${clips[i].slug}'),
              clip: clips[i],
              width: d.landscapeWidth,
              onTap: () => playTwitchClip(context, clips[i]),
            ),
          ),
        ),
      if (recent.isNotEmpty)
        gap(
          MediaRow(
            key: const ValueKey('twitch-channel-home-videos'),
            title: l.twitchChannelRecentVideos,
            itemCount: recent.length,
            height: twitchRowHeight(d, scaler, extra: 8),
            onSeeAll: () => onTab(TwitchChannelTab.videos),
            itemBuilder: (context, i) => TwitchVodCard(
              // The key of the VOD on the channel page since TWI-013.
              key: ValueKey('twitch-vod-${recent[i].id}'),
              video: recent[i],
              width: d.landscapeWidth,
              now: now,
              showChannel: false,
              onTap: () => playTwitchVideo(context, recent[i]),
            ),
          ),
        ),
    ];
    if (children.isEmpty) {
      return _empty(context, loading: false, text: l.twitchNoVods);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// Width of a hero card: the page, at most a comfortable 16:9 frame.
double _heroWidth(BuildContext context) {
  final d = KDensity.of(context);
  final page =
      MediaQuery.sizeOf(context).width - d.pageInsets.left - d.pageInsets.right;
  return page.clamp(200.0, d.isTv ? 620.0 : 760.0);
}

/// A 16:9 frame with a caption beside it (wide) or below it (phone).
class _Hero extends StatelessWidget {
  const _Hero({
    required this.heroKey,
    required this.seed,
    required this.imageUrl,
    required this.overlays,
    required this.caption,
    required this.onTap,
    required this.semanticLabel,
  });

  final Key heroKey;
  final String seed;
  final String? imageUrl;
  final List<Widget> overlays;
  final Widget caption;
  final VoidCallback onTap;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final wide = !d.isPhone && MediaQuery.sizeOf(context).width >= 900;
    final frameWidth = wide ? _heroWidth(context) * .62 : _heroWidth(context);
    final frame = SizedBox(
      width: frameWidth,
      child: KFocusable(
        key: heroKey,
        onActivate: onTap,
        semanticLabel: semanticLabel,
        builder: (context, focused) => AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(d.cardRadius),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Artwork(url: imageUrl, seed: seed, style: ArtStyle.backdrop),
                ...overlays,
              ],
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
      child: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                frame,
                SizedBox(width: d.gap * 1.5),
                Expanded(child: caption),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [frame, const SizedBox(height: 12), caption],
            ),
    );
  }
}

/// A dark pill over artwork.
class _ArtPill extends StatelessWidget {
  const _ArtPill({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: KColors.scrimStrong,
      borderRadius: BorderRadius.circular(4),
    ),
    child: DefaultTextStyle.merge(
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: KColors.onArt, fontWeight: FontWeight.w600),
      child: child,
    ),
  );
}

/// «Сейчас в эфире»: the stream's current frame, viewers, uptime.
class _LiveHero extends StatelessWidget {
  const _LiveHero({
    required this.channel,
    required this.stream,
    required this.now,
  });

  final TwitchChannel channel;
  final TwitchStream stream;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final started = stream.startedAt;
    void watch() => playTwitch(context, TwitchPlayTarget.live(channel.login));
    return _Hero(
      heroKey: const ValueKey('twitch-channel-home-live'),
      seed: 'live-${stream.login}',
      imageUrl: stream.preview(1280, 720),
      semanticLabel: l.twitchWatchLive,
      onTap: watch,
      overlays: [
        const Positioned(left: 10, top: 10, child: LiveBadge()),
        Positioned(
          left: 10,
          bottom: 10,
          child: _ArtPill(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.person, size: 13, color: KColors.onArt),
                const SizedBox(width: 4),
                Text(
                  l.twitchChannelViewers(
                    stream.viewers,
                    exactCount(context, stream.viewers),
                  ),
                  key: const ValueKey('twitch-channel-home-viewers'),
                ),
              ],
            ),
          ),
        ),
        Center(
          child: Icon(
            Icons.play_circle_fill_rounded,
            size: 56,
            color: KColors.onArt.withValues(alpha: .85),
          ),
        ),
      ],
      caption: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l.twitchLiveNow, style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          Text(
            stream.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 6),
          Text(
            [
              ?stream.gameName,
              if (started != null && now.isAfter(started))
                l.twitchChannelOnAirFor(formatLength(now.difference(started))),
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// «Последний эфир» with «Продолжить» when it was started.
class _LastBroadcastHero extends StatelessWidget {
  const _LastBroadcastHero({required this.video, required this.now});

  final TwitchVideo video;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final progress = video.progress;
    final started =
        progress != null && !progress.watched && progress.positionMs > 0;
    void play() => playTwitchVideo(context, video);
    return _Hero(
      heroKey: const ValueKey('twitch-channel-home-last'),
      seed: 'vod-${video.id}',
      imageUrl: twitchImage(video.thumbnailUrl, 1280, 720),
      semanticLabel: video.title,
      onTap: play,
      overlays: [
        Positioned(
          right: 10,
          bottom: started ? 18 : 10,
          child: _ArtPill(child: Text(formatLength(video.duration))),
        ),
        if (video.subOnly)
          Center(
            child: Icon(Icons.lock_rounded, color: KColors.onArt, size: 30),
          ),
        if (started)
          Positioned(
            left: 10,
            right: 10,
            bottom: 8,
            child: KProgressBar(value: progress.fraction),
          ),
      ],
      caption: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l.twitchChannelLastStream, style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          Text(
            video.title.isEmpty ? video.displayName : video.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 6),
          Text(
            timeAgo(l, now, video.publishedAt),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          KButton(
            key: const ValueKey('twitch-channel-home-continue'),
            primary: true,
            icon: Icons.play_arrow_rounded,
            label: started ? l.twitchChannelContinue : l.twitchChannelWatch,
            onPressed: play,
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------- videos

class ChannelVideosTab extends StatelessWidget {
  const ChannelVideosTab({super.key, required this.data});

  final TwitchChannelData data;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final now = Services.of(context).clock();
    final game = data.game;
    final gameName = game == null
        ? null
        : data.categories.where((c) => c.id == game).firstOrNull?.name ?? game;
    final videos = data.videos;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChannelPills(
          bottom: 8,
          children: [
            for (final (type, label) in [
              (TwitchVideoType.archive, l.twitchChannelFilterArchive),
              (TwitchVideoType.highlight, l.twitchTabHighlights),
              (TwitchVideoType.upload, l.twitchChannelFilterUpload),
            ])
              FilterPill(
                key: ValueKey('twitch-videos-type-${type.name}'),
                label: label,
                selected: data.videoType == type,
                onTap: () => data.setVideoType(type),
              ),
          ],
        ),
        ChannelPills(
          children: [
            for (final (sort, label) in [
              (TwitchVideoSort.time, l.twitchChannelSortNew),
              (TwitchVideoSort.views, l.twitchChannelSortPopular),
            ])
              FilterPill(
                key: ValueKey('twitch-videos-sort-${sort.name}'),
                label: label,
                selected: data.videoSort == sort,
                onTap: () => data.setVideoSort(sort),
              ),
            if (gameName != null)
              FilterPill(
                key: const ValueKey('twitch-videos-game'),
                icon: Icons.close,
                label: l.twitchChannelGameFilter(gameName),
                semanticLabel: l.twitchChannelShowAll,
                selected: true,
                onTap: () => data.setGame(null),
              ),
          ],
        ),
        if (videos == null)
          _empty(context, loading: true)
        else if (videos.isEmpty)
          _empty(context, loading: false, text: l.twitchNoVods)
        else
          channelGrid(
            context,
            videos.length,
            extra: 8,
            (i) => TwitchVodCard(
              key: ValueKey('twitch-vod-${videos[i].id}'),
              video: videos[i],
              width: double.infinity,
              now: now,
              showChannel: false,
              onTap: () => playTwitchVideo(
                context,
                videos[i],
                // TWI-027: from a category, the part of that game.
                gameId: game,
              ),
            ),
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------ clips

String clipPeriodLabel(AppLocalizations l, TwitchClipPeriod p) => switch (p) {
  TwitchClipPeriod.day => l.twitchChannelClipsDay,
  TwitchClipPeriod.week => l.twitchChannelClipsWeek,
  TwitchClipPeriod.month => l.twitchChannelClipsMonth,
  TwitchClipPeriod.all => l.twitchChannelClipsAll,
};

class ChannelClipsTab extends StatelessWidget {
  const ChannelClipsTab({super.key, required this.data});

  final TwitchChannelData data;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final clips = data.clips;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChannelPills(
          children: [
            for (final p in TwitchClipPeriod.values)
              FilterPill(
                key: ValueKey('twitch-clips-period-${p.name}'),
                label: clipPeriodLabel(l, p),
                selected: data.clipPeriod == p,
                onTap: () => data.setClipPeriod(p),
              ),
          ],
        ),
        if (clips == null)
          _empty(context, loading: true)
        else if (clips.isEmpty)
          _empty(context, loading: false, text: l.twitchNoClips)
        else
          channelGrid(
            context,
            clips.length,
            (i) => TwitchClipCard(
              key: ValueKey('twitch-clip-${clips[i].slug}'),
              clip: clips[i],
              width: double.infinity,
              onTap: () => playTwitchClip(context, clips[i]),
            ),
          ),
      ],
    );
  }
}

// --------------------------------------------------------------- schedule

/// A scheduled broadcast with «Напомнить».
class ScheduleTile extends StatelessWidget {
  const ScheduleTile({
    super.key,
    required this.channel,
    required this.segment,
    required this.reminders,
  });

  final TwitchChannel channel;
  final TwitchScheduleSegment segment;
  final TwitchReminders reminders;

  Future<void> _toggle(BuildContext context) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final alertsOn = Services.read(context).liveNotifications.enabled;
    final result = await reminders.toggle(channel, segment);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(switch (result) {
          TwitchReminderResult.cleared => l.twitchChannelReminderCleared,
          TwitchReminderResult.set when !alertsOn =>
            l.twitchChannelReminderNoAlerts,
          TwitchReminderResult.set => l.twitchChannelReminderSet(
            channel.displayName,
          ),
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final now = Services.of(context).clock();
    final s = segment;
    final hours = s.start.difference(now).inHours;
    return ListenableBuilder(
      listenable: reminders,
      builder: (context, _) {
        final on = reminders.isSet(channel.login, s.id);
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: KColors.bgElevated,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(Icons.event_outlined, color: KColors.textSecondary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        formatScheduleTime(context, s.start),
                        if (hours >= 1 && hours < 48) l.twitchInHours(hours),
                      ].join(' · '),
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      [s.title, ?s.categoryName].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              KButton(
                key: ValueKey('twitch-remind-${s.id}'),
                icon: on
                    ? Icons.notifications_active
                    : Icons.notifications_none_outlined,
                label: on ? l.twitchChannelReminderOn : l.twitchChannelRemind,
                onPressed: () => _toggle(context),
              ),
            ],
          ),
        );
      },
    );
  }
}

class ChannelScheduleTab extends StatelessWidget {
  const ChannelScheduleTab({
    super.key,
    required this.data,
    required this.reminders,
  });

  final TwitchChannelData data;
  final TwitchReminders reminders;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final schedule = data.page.schedule;
    if (schedule.isEmpty) {
      return _empty(context, loading: !data.loaded, text: l.twitchNoSchedule);
    }
    return FocusTraversalGroup(
      child: Column(
        children: [
          for (final s in schedule)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: d.pageInsets.left,
                vertical: 4,
              ),
              child: ScheduleTile(
                channel: data.channel,
                segment: s,
                reminders: reminders,
              ),
            ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------- categories

class ChannelCategoriesTab extends StatelessWidget {
  const ChannelCategoriesTab({
    super.key,
    required this.data,
    required this.onPick,
  });

  final TwitchChannelData data;

  /// A game was picked: «Записи» filtered by it.
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final categories = data.categories;
    if (categories.isEmpty) {
      return _empty(
        context,
        loading: !data.loaded,
        text: l.twitchChannelNoCategories,
      );
    }
    final width = d.isTv ? 120.0 : (d.isPhone ? 104.0 : 132.0);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.twitchChannelCategoriesHint, style: theme.textTheme.bodySmall),
          SizedBox(height: d.isTv ? 10 : 14),
          FocusTraversalGroup(
            child: Wrap(
              spacing: d.gap,
              runSpacing: d.gap,
              children: [
                for (final c in categories)
                  SizedBox(
                    width: width,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        KFocusable(
                          key: ValueKey('twitch-channel-category-${c.id}'),
                          onActivate: () => onPick(c.id),
                          semanticLabel: c.name,
                          builder: (context, focused) => AspectRatio(
                            aspectRatio: 3 / 4,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Artwork(
                                  url: twitchImage(c.boxArtUrl, 285, 380),
                                  seed: 'game-${c.id}',
                                  style: ArtStyle.poster,
                                ),
                                Align(
                                  alignment: Alignment.bottomCenter,
                                  child: SizedBox(
                                    height: 4,
                                    width: double.infinity,
                                    child: ColoredBox(
                                      color: categoryColor(c.id),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          c.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ about

final _link = RegExp(r'https?://[^\s<>"()]+', caseSensitive: false);

/// The http(s) links in a channel description, in order, without doubles.
List<Uri> descriptionLinks(String text) {
  final out = <Uri>[];
  for (final m in _link.allMatches(text)) {
    var raw = m.group(0)!;
    // A sentence's full stop or comma is not part of the link.
    while (raw.isNotEmpty && '.,;:!?'.contains(raw[raw.length - 1])) {
      raw = raw.substring(0, raw.length - 1);
    }
    final u = Uri.tryParse(raw);
    if (u == null || u.host.isEmpty) continue;
    if (u.scheme != 'https' && u.scheme != 'http') continue;
    if (!out.contains(u)) out.add(u);
  }
  return out;
}

class ChannelAboutTab extends StatelessWidget {
  const ChannelAboutTab({super.key, required this.data});

  final TwitchChannelData data;

  Future<void> _open(BuildContext context, Uri url, {required bool tv}) async {
    if (tv || !await openExternalLink(url)) {
      if (context.mounted) await showOpenOnTwitch(context, url.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final c = data.channel;
    final about = c.description?.trim() ?? '';
    final links = descriptionLinks(about);
    final followers = data.followers;
    final kind = switch (c.type) {
      TwitchBroadcasterType.partner => l.twitchChannelPartner,
      TwitchBroadcasterType.affiliate => l.twitchChannelAffiliate,
      TwitchBroadcasterType.normal => null,
    };
    final facts = [
      if (followers != null)
        l.twitchChannelFollowers(followers, exactCount(context, followers)),
      ?kind,
    ];
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (facts.isNotEmpty) ...[
              Text(
                facts.join(' · '),
                key: const ValueKey('twitch-channel-about-facts'),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 12),
            ],
            Text(
              about.isEmpty ? l.twitchChannelNoDescription : about,
              style: theme.textTheme.bodyMedium,
            ),
            if (links.isNotEmpty) ...[
              const SizedBox(height: 12),
              FocusTraversalGroup(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final u in links)
                      KButton(
                        key: ValueKey('twitch-channel-link-${u.host}${u.path}'),
                        icon: Icons.link,
                        label: '${u.host}${u.path == '/' ? '' : u.path}',
                        onPressed: () => _open(context, u, tv: d.isTv),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            // TWI-037 brings the panels into the app; until then, Twitch.
            KButton(
              key: const ValueKey('twitch-channel-panels'),
              icon: Icons.dashboard_outlined,
              label: l.twitchChannelPanelsOnTwitch,
              onPressed: () => showOpenOnTwitch(
                context,
                '${c.url}/about', // l10n-ignore
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Keeps a [TwitchReminders] loaded for the page's lifetime.
TwitchReminders channelReminders(BuildContext context) {
  final services = Services.read(context);
  final r = TwitchReminders(
    preferences: services.preferences,
    twitch: services.twitch,
  );
  unawaited(r.load());
  return r;
}
