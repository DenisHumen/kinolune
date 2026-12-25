// SPDX-License-Identifier: MPL-2.0
//
// The tabs of the channel page (TWI-036), like the Twitch app's:
// «Главная» (the next scheduled stream with «Напомнить»; the best clips of
// the week; recent broadcasts — what is on air and the last broadcast stand
// in the picture of the page, DSN-054), «Записи» (broadcasts, highlights,
// uploads; newest or popular; by category), «Клипы» (24 hours, 7 days,
// 30 days, all time; played in the app), «Расписание» (with «Напомнить»),
// «Категории» (games from the chapters; a game filters «Записи») and «О
// канале» (description and its links, followers, partner or affiliate,
// the channel's panels, TWI-037). What a list shows is chosen in one row of
// chips over it. Every control is a focusable widget, so a TV remote walks
// the page (chips, then the cards).

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_services.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_backend.dart';
import '../../../twitch/twitch_models.dart';
import '../../../widgets/artwork.dart';
import '../../../widgets/cards.dart';
import '../../../widgets/focusable.dart';
import '../../../widgets/glass_pill.dart' show FilterPill;
import '../../../widgets/thing_row.dart';
import '../../twitch_screen.dart' show formatScheduleTime;
import '../stream_parts.dart';
import '../twitch_browse.dart' show twitchCover;
import '../twitch_play.dart';
import '../twitch_widgets.dart';
import 'channel_data.dart';
import 'channel_links.dart';
import 'channel_reminders.dart';
import 'clip_player.dart';

/// `128 904` in the UI language.
String exactCount(BuildContext context, int n) =>
    NumberFormat.decimalPattern(Localizations.localeOf(context).toLanguageTag())
        .format(n);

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
    loading ? const StreamShapes(rows: 1) : StreamNote(text: text ?? '');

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
    final next = data.nextSegment;
    final clips = data.weekClips;
    final recent = data.page.vods;
    final scaler = MediaQuery.textScalerOf(context);
    Widget gap(Widget child) => Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: child,
    );
    if (!data.loaded) return _empty(context, loading: true);
    final children = <Widget>[
      if (next != null)
        gap(
          Padding(
            padding: EdgeInsets.symmetric(horizontal: d.pageInsets.left - 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    l.twitchChannelNextStream,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(height: 4),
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
        ChipRow(
          children: [
            ChoicePill<TwitchVideoType>(
              key: const ValueKey('twitch-videos-type'),
              name: l.twitchTabVods,
              value: data.videoType,
              choices: [
                for (final (type, label) in [
                  (TwitchVideoType.archive, l.twitchChannelFilterArchive),
                  (TwitchVideoType.highlight, l.twitchTabHighlights),
                  (TwitchVideoType.upload, l.twitchChannelFilterUpload),
                ])
                  (
                    value: type,
                    label: label,
                    key: ValueKey('twitch-videos-type-${type.name}'),
                  ),
              ],
              onPicked: data.setVideoType,
            ),
            ChoicePill<TwitchVideoSort>(
              key: const ValueKey('twitch-videos-sort'),
              name: l.twitchSort,
              icon: Icons.swap_vert_rounded,
              value: data.videoSort,
              choices: [
                for (final (sort, label) in [
                  (TwitchVideoSort.time, l.twitchChannelSortNew),
                  (TwitchVideoSort.views, l.twitchChannelSortPopular),
                ])
                  (
                    value: sort,
                    label: label,
                    key: ValueKey('twitch-videos-sort-${sort.name}'),
                  ),
              ],
              onPicked: data.setVideoSort,
            ),
            if (gameName != null)
              FilterPill(
                key: const ValueKey('twitch-videos-game'),
                icon: Icons.close_rounded,
                label: gameName,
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
        ChipRow(
          children: [
            ChoicePill<TwitchClipPeriod>(
              key: const ValueKey('twitch-clips-period'),
              name: l.twitchTabClips,
              icon: Icons.schedule_rounded,
              value: data.clipPeriod,
              choices: [
                for (final p in TwitchClipPeriod.values)
                  (
                    value: p,
                    label: clipPeriodLabel(l, p),
                    key: ValueKey('twitch-clips-period-${p.name}'),
                  ),
              ],
              onPicked: data.setClipPeriod,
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
    final now = Services.of(context).clock();
    final s = segment;
    final hours = s.start.difference(now).inHours;
    return ListenableBuilder(
      listenable: reminders,
      builder: (context, _) {
        final on = reminders.isSet(channel.login, s.id);
        final key = ValueKey('twitch-remind-${s.id}');
        final icon = on
            ? Icons.notifications_active_rounded
            : Icons.notifications_none_rounded;
        final label = on ? l.twitchChannelReminderOn : l.twitchChannelRemind;
        return LayoutBuilder(
          builder: (context, box) => ThingRow(
            picture: _Day(s.start),
            title: s.title.isEmpty ? (s.categoryName ?? '') : s.title,
            detail: [
              formatScheduleTime(context, s.start),
              if (hours >= 1 && hours < 48) l.twitchInHours(hours),
              if (s.title.isNotEmpty) ?s.categoryName,
            ].join(' · '),
            actions: [
              if (box.maxWidth >= 620)
                KButton(
                  key: key,
                  icon: icon,
                  label: label,
                  onPressed: () => _toggle(context),
                )
              else
                RowButton(
                  key: key,
                  icon: icon,
                  label: label,
                  filled: true,
                  onPressed: () => _toggle(context),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// The day of a broadcast, as on a leaf of a calendar.
class _Day extends StatelessWidget {
  const _Day(this.day);

  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final tag = Localizations.localeOf(context).toLanguageTag();
    final side = ThingPicture.heightOf(context);
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: side,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: KColors.overlay(.09),
            borderRadius: BorderRadius.circular(d.cardRadius * .5),
          ),
          // The leaf keeps its size: what it says stands beside it in words.
          child: MediaQuery.withNoTextScaling(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  DateFormat.E(tag).format(day),
                  style: TextStyle(
                    fontSize: side * .22,
                    height: 1.1,
                    color: KColors.textSecondary,
                  ),
                ),
                Text(
                  '${day.day}',
                  style: TextStyle(
                    fontSize: side * .42,
                    height: 1.1,
                    fontWeight: FontWeight.w600,
                    color: KColors.textPrimary,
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
                horizontal: d.pageInsets.left - 12,
                vertical: 2,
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
          Text(
            l.twitchChannelCategoriesHint,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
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
                          lift: true,
                          builder: (context, focused) => AspectRatio(
                            aspectRatio: 3 / 4,
                            child: Artwork(
                              url: twitchCover(c),
                              seed: 'category-${c.id}',
                              style: ArtStyle.poster,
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

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final c = data.channel;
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
      // DSN-047: the panels take the whole width, in columns.
      child: SizedBox(
        width: double.infinity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (facts.isNotEmpty) ...[
              Text(
                facts.join(' · '),
                key: const ValueKey('twitch-channel-about-facts'),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 12),
            ],
            // TWI-037: the description with clickable links, the panels
            // (full builds with the signed flag) or «Все панели — на Twitch».
            ChannelLinksView(data: data.links, channelUrl: c.url),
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
