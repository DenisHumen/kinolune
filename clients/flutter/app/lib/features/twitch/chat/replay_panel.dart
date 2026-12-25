// SPDX-License-Identifier: MPL-2.0
//
// The chat panel of a Twitch recording (TWI-016): the live chat panel
// (TWI-012) over a [ReplayChatFeed], read-only, with the delay buttons
// («Показывать чат раньше / позже», ±1 s, up to ±30 s) in its header,
// a spinner until the first lines and «Чат записи недоступен» when Twitch
// gives no chat (the video plays on).

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../widgets/k_waiting.dart';
import '../../../widgets/thing_row.dart' show RowButton;
import 'chat_host.dart';
import 'replay_feed.dart';

class TwitchReplayChatPanel extends StatelessWidget {
  const TwitchReplayChatPanel({super.key, required this.feed});

  final ReplayChatFeed feed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Stack(
      fit: StackFit.expand,
      children: [
        ValueListenableBuilder<Duration>(
          valueListenable: feed.delay,
          builder: (context, delay, _) {
            final s = delay.inSeconds;
            return TwitchAppChatPanel(
              key: const ValueKey('twitch-replay-chat'),
              feed: feed,
              showInput: false,
              title: l.twitchReplayChatTitle,
              subtitle: s == 0
                  ? l.twitchReplayChatInSync
                  : s > 0
                  ? l.twitchReplayChatLater(s)
                  : l.twitchReplayChatSooner(-s),
              actions: [
                RowButton(
                  key: const ValueKey('twitch-replay-sooner'),
                  label: l.twitchReplayChatShowSooner,
                  icon: Icons.remove_rounded,
                  onPressed: () =>
                      feed.setDelay(feed.delay.value - kChatReplayDelayStep),
                ),
                if (s != 0)
                  RowButton(
                    key: const ValueKey('twitch-replay-sync'),
                    label: l.twitchReplayChatResetDelay,
                    icon: Icons.sync_rounded,
                    onPressed: () => feed.setDelay(Duration.zero),
                  ),
                RowButton(
                  key: const ValueKey('twitch-replay-later'),
                  label: l.twitchReplayChatShowLater,
                  icon: Icons.add_rounded,
                  onPressed: () =>
                      feed.setDelay(feed.delay.value + kChatReplayDelayStep),
                ),
              ],
            );
          },
        ),
        ValueListenableBuilder<ChatReplayStatus>(
          valueListenable: feed.status,
          builder: (context, status, _) => switch (status) {
            ChatReplayStatus.ready => const SizedBox.shrink(),
            ChatReplayStatus.loading => Center(
              key: const ValueKey('twitch-replay-loading'),
              child: Semantics(
                label: l.twitchReplayChatLoading,
                child: const KWaiting(size: 40),
              ),
            ),
            ChatReplayStatus.unavailable => _Unavailable(),
          },
        ),
      ],
    );
  }
}

class _Unavailable extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    // Under the header of the panel, which stays.
    return Center(
      key: const ValueKey('twitch-replay-unavailable'),
      child: Padding(
        padding: EdgeInsets.all(d.gap * 1.5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l.twitchReplayChatUnavailable,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              l.twitchReplayChatUnavailableHint,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: KColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
