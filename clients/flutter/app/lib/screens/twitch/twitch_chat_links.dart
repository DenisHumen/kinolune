// SPDX-License-Identifier: MPL-2.0
//
// «Ссылки канала» beside the stream (TWI-037): the chat panel gets a list
// with the channel's panels and links (GQL panels in full builds, the Helix
// description's links everywhere) after «Чат» and «Упоминания». Without any
// link the panel stays chat only, as before.

import 'package:material_ui/material_ui.dart';

import '../../features/twitch/chat/chat_model.dart' show ChatFeed;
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

/// Whether [data] deserves a list beside the chat: any link, or any panel.
bool twitchHasLinks(ChannelLinksData? data) =>
    data != null &&
    (data.links.isNotEmpty || (data.panels?.isNotEmpty ?? false));

/// The list of [data] for a chat panel; null while loading or when there is
/// nothing to show. [channelUrl] is `https://www.twitch.tv/<login>`.
Widget? twitchChatLinks(ChannelLinksData? data, String channelUrl) =>
    data == null || !twitchHasLinks(data)
    ? null
    : ChannelLinksView(
        data: data,
        channelUrl: channelUrl,
        showDescription: false,
      );
