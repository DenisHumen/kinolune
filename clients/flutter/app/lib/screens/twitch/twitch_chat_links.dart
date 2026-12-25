// SPDX-License-Identifier: MPL-2.0
//
// «Ссылки канала» beside the stream (TWI-037): the chat panel gets a list
// with the channel's panels and links (GQL panels in full builds, the Helix
// description's links everywhere) after «Чат» and «Упоминания». Without any
// link the panel stays chat only, as before.

import 'package:material_ui/material_ui.dart';

import 'channel/channel_links.dart';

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
