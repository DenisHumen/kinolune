// SPDX-License-Identifier: MPL-2.0
//
// A Twitch VOD in Home's «Продолжить просмотр» (DSN-033): the VOD's
// thumbnail, the channel's round avatar and name on it; under it the
// stream's title and «category · air date · time left». Without a
// thumbnail the channel's avatar, blurred, fills the still.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/format.dart';
import '../widgets/watched_art.dart' show BlurredArt;
import 'home_feed.dart';
import 'twitch/twitch_widgets.dart' show TwitchAccountAvatar;

/// «Just Chatting · 3 дек. · осталось 4 ч 46 мин»: what is known of [e].
String continueVodCaption(BuildContext context, ContinueEntry e) {
  final aired = e.airedAt;
  return [
    ?e.category,
    if (aired != null)
      MaterialLocalizations.of(context).formatShortMonthDay(aired.toLocal()),
    formatRemaining(context.l10n, e.progress),
  ].join(' · ');
}

/// The channel's round avatar with a thin light rim, readable on any
/// thumbnail; the first letter of the name without a picture.
class ContinueVodAvatar extends StatelessWidget {
  const ContinueVodAvatar({super.key, required this.entry, this.size = 20});

  final ContinueEntry entry;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    padding: const EdgeInsets.all(1),
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: KColors.onArt.withValues(alpha: .7),
      boxShadow: [
        BoxShadow(blurRadius: 6, color: KColors.sunken.withValues(alpha: .4)),
      ],
    ),
    child: TwitchAccountAvatar(
      login: entry.channelName ?? entry.id,
      name: entry.channelName ?? '',
      url: entry.channelAvatarUrl,
      size: size - 2,
    ),
  );
}

/// The still of a VOD without a thumbnail: the channel's avatar blurred
/// over the whole still and, in the middle, the avatar itself; a calm
/// video glyph when even the avatar is unknown.
class ContinueVodArt extends StatelessWidget {
  const ContinueVodArt({super.key, required this.entry});

  final ContinueEntry entry;

  @override
  Widget build(BuildContext context) {
    final avatar = entry.channelAvatarUrl;
    final hasAvatar = avatar != null && avatar.isNotEmpty;
    return LayoutBuilder(
      key: ValueKey('continue-vod-art-${entry.id}'),
      builder: (context, c) => Stack(
        fit: StackFit.expand,
        children: [
          if (hasAvatar) ...[
            BlurredArt(url: avatar, seed: 'avatar-${entry.id}'),
            ColoredBox(color: KColors.sunken.withValues(alpha: .35)),
          ] else
            ColoredBox(color: KColors.sunken),
          Center(
            child: !hasAvatar && entry.channelName == null
                ? Icon(
                    Icons.video_library_outlined,
                    size: c.maxHeight * .3,
                    color: KColors.onArt.withValues(alpha: .55),
                  )
                : ContinueVodAvatar(entry: entry, size: c.maxHeight * .42),
          ),
        ],
      ),
    );
  }
}
