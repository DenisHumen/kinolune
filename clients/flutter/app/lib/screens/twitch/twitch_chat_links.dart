// SPDX-License-Identifier: MPL-2.0
//
// «Чат | Ссылки канала» beside the stream on a computer (TWI-037): the
// side chat panel gets a second tab with the channel's panels and links
// (GQL panels in full builds, the Helix description's links everywhere).
// Without any link the panel stays chat only, as before.

import 'package:material_ui/material_ui.dart';

import '../../features/twitch/chat/chat_model.dart' show ChatFeed;
import '../../l10n/l10n.dart';
import 'channel/channel_links.dart';

/// The broadcaster id without a Twitch account, for the channel's panels:
/// the chat learns it a moment after joining. [chat] gives the open chat
/// (null: gone, stop waiting). Null when nothing would ask for panels.
Future<String?> channelIdFromChat(ChatFeed? Function() chat) async {
  if (channelPanelsLoader == null) return null;
  for (var i = 0; i < 30; i++) {
    final feed = chat();
    if (feed == null) return null;
    if (feed.channelId case final id?) return id;
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  return null;
}

/// The side chat panel with a «Ссылки канала» tab when [links] has any.
class TwitchChatWithLinks extends StatefulWidget {
  const TwitchChatWithLinks({
    super.key,
    required this.chat,
    required this.links,
    required this.channelUrl,
  });

  /// The chat panel; kept alive while the links tab is shown.
  final Widget chat;

  /// Null while loading or when there is nothing to show.
  final ChannelLinksData? links;

  /// `https://www.twitch.tv/<login>`.
  final String channelUrl;

  /// Whether [data] deserves a tab: any link, or any panel.
  static bool hasLinks(ChannelLinksData? data) =>
      data != null &&
      (data.links.isNotEmpty || (data.panels?.isNotEmpty ?? false));

  @override
  State<TwitchChatWithLinks> createState() => _TwitchChatWithLinksState();
}

class _TwitchChatWithLinksState extends State<TwitchChatWithLinks> {
  int _tab = 0;

  /// The links often come after the chat: with a key of its own the chat
  /// moves under the tabs instead of starting over (its panel closes the
  /// connection when it goes).
  final _chatKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final links = widget.links;
    final chat = KeyedSubtree(key: _chatKey, child: widget.chat);
    if (!TwitchChatWithLinks.hasLinks(links)) return chat;
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: Row(
            children: [
              _TabButton(
                key: const ValueKey('twitch-side-tab-chat'),
                selected: _tab == 0,
                onTap: () => setState(() => _tab = 0),
                child: Text(l.twitchChatUxTabChat),
              ),
              const SizedBox(width: 4),
              _TabButton(
                key: const ValueKey('twitch-side-tab-links'),
                selected: _tab == 1,
                onTap: () => setState(() => _tab = 1),
                child: ChannelLinksTabLabel(count: links!.links.length),
              ),
            ],
          ),
        ),
        Expanded(
          // The chat stays mounted: it keeps its lines and its listener.
          child: IndexedStack(
            index: _tab,
            children: [
              chat,
              SingleChildScrollView(
                key: const ValueKey('twitch-side-links'),
                padding: const EdgeInsets.all(12),
                child: ChannelLinksView(
                  data: links,
                  channelUrl: widget.channelUrl,
                  showDescription: false,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    super.key,
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.onSurface.withValues(alpha: 0.12)
                : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: DefaultTextStyle.merge(
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurface.withValues(
                alpha: selected ? 1 : 0.7,
              ),
            ),
            child: IconTheme.merge(
              data: IconThemeData(
                color: theme.colorScheme.onSurface.withValues(
                  alpha: selected ? 1 : 0.7,
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
