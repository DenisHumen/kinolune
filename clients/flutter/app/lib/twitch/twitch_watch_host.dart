// SPDX-License-Identifier: MPL-2.0
//
// TWI-038 on the receiving side: a phone shows «На “ТВ” идёт <канал> —
// Открыть чат» when another device of the family starts a live stream, and
// a link the TV user sent «на телефон» (TWI-037) arrives as a card with
// «Открыть». TVs show neither.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../features/twitch/chat/sent_bubble.dart';
import '../notices/in_app_notices.dart';
import '../notices/notifier.dart';
import '../screens/twitch/channel/channel_links.dart';
import '../screens/twitch/twitch_remote_chat_screen.dart';
import '../screens/twitch/twitch_play.dart' show playTwitch;
import 'twitch_service.dart';
import 'twitch_watch_remote.dart';

/// [TwitchWatchController.sendLink] kind of the TV's Twitch sign-in page.
const twitchSignInLinkKind = 'twitch-sign-in';

/// The TV user wants to write in the chat of the stream on air: the phone's
/// card opens its chat (TWI-021). The link is the channel's page.
const twitchReplyLinkKind = 'twitch-reply';

/// The TV user sends what plays to the phone: the card plays it there
/// (TWI-021). The link is the channel's or the VOD's page.
const twitchPlayLinkKind = 'twitch-play';

/// The id of the «идёт эфир» card of [deviceId].
String twitchWatchNoticeId(String deviceId) => 'twitch-watch-$deviceId';

/// Posts the TWI-038 cards of [controller] through [notifier] (SUB-005).
class TwitchWatchHost extends StatefulWidget {
  const TwitchWatchHost({
    super.key,
    required this.controller,
    required this.notifier,
    required this.navigatorKey,
    required this.phone,
    required this.tv,
    required this.child,
  });

  final TwitchWatchController controller;
  final Notifier notifier;
  final GlobalKey<NavigatorState> navigatorKey;

  /// The «идёт эфир» card is for phones.
  final bool phone;

  /// TVs show no cards (they are the playing side).
  final bool tv;
  final Widget child;

  @override
  State<TwitchWatchHost> createState() => _TwitchWatchHostState();
}

class _TwitchWatchHostState extends State<TwitchWatchHost> {
  StreamSubscription<RemoteTwitchWatch>? _started;
  StreamSubscription<
    ({String deviceId, String? name, String url, String? kind})
  >?
  _links;
  StreamSubscription<({String deviceId, String? name, String text})>? _sent;
  final _bubbles = SentBubbleOverlay();

  @override
  void initState() {
    super.initState();
    if (widget.phone) _started = widget.controller.started.listen(_onStarted);
    if (!widget.tv) _links = widget.controller.links.listen(_onLink);
    // TWI-039: a message the phone posted to the stream playing here.
    if (!widget.phone) _sent = widget.controller.sent.listen(_onSent);
    // TWI-037/038: «Отправить на телефон» in the QR dialog of a link.
    channelLinkToPhone = widget.controller.sendLink;
  }

  void _onStarted(RemoteTwitchWatch w) {
    final device = w.deviceName;
    final channel = w.state.name;
    widget.notifier.post(
      InAppNotice(
        id: twitchWatchNoticeId(w.deviceId),
        kind: InAppNoticeKind.twitchChat,
        title: (l) => device == null
            ? l.twitchRemoteChatNoticeSome(channel)
            : l.twitchRemoteChatNotice(device, channel),
        body: (l) => w.state.title ?? '',
        actionLabel: (l) => l.twitchRemoteChatOpen,
        onAction: (_) => widget.navigatorKey.currentState?.push(
          MaterialPageRoute<void>(
            builder: (_) => TwitchRemoteChatScreen(
              controller: widget.controller,
              deviceId: w.deviceId,
            ),
          ),
        ),
        duration: const Duration(seconds: 20),
      ),
    );
  }

  void _onSent(({String deviceId, String? name, String text}) m) {
    // This host is above the navigator: the bubble goes into its overlay.
    final overlay = widget.navigatorKey.currentState?.overlay;
    if (overlay == null || !mounted) return;
    _bubbles.show(
      context,
      SentBubbleData(
        kind: SentBubbleKind.sent,
        pieces: sentPieces(m.text, const [], (_) => null),
      ),
      overlay: overlay,
    );
  }

  void _onLink(({String deviceId, String? name, String url, String? kind}) m) {
    final link = ChannelLink.parse(m.url);
    if (link == null) return;
    final device = m.name;
    if (m.kind == twitchSignInLinkKind && link.domain == 'twitch.tv') {
      // TWI-021: the TV's Twitch sign-in, its code already in the link.
      widget.notifier.post(
        InAppNotice(
          id: 'twitch-sign-in-${m.deviceId}',
          kind: InAppNoticeKind.twitchChat,
          title: (l) => device == null
              ? l.twitchRemoteSignInNoticeSome
              : l.twitchRemoteSignInNotice(device),
          body: (l) => l.twitchRemoteSignInBody,
          actionLabel: (l) => l.twitchRemoteSignInOpen,
          onAction: (context) => openChannelLink(context, link),
          duration: const Duration(minutes: 5),
        ),
      );
      return;
    }
    if (link.domain == 'twitch.tv' && _onTvCard(m)) return;
    widget.notifier.post(
      InAppNotice(
        id: 'twitch-link-${m.deviceId}-${link.url}',
        kind: InAppNoticeKind.twitchChat,
        title: (l) => device == null
            ? l.twitchRemoteLinkNoticeSome
            : l.twitchRemoteLinkNotice(device),
        body: (l) => l.twitchLinksOpensInBrowser(link.domain),
        actionLabel: (l) => l.twitchRemoteLinkOpen,
        onAction: (context) => openChannelLink(context, link),
        duration: const Duration(seconds: 30),
      ),
    );
  }

  /// TWI-021: «Ответить с телефона» and «Показать на телефоне» of the TV's
  /// information panel. False: not one of them.
  bool _onTvCard(
    ({String deviceId, String? name, String url, String? kind}) m,
  ) {
    final target = twitchTargetOfUrl(m.url);
    if (target == null) return false;
    final device = m.name;
    switch (m.kind) {
      case twitchReplyLinkKind when target.isLive:
        final channel =
            widget.controller.of(m.deviceId)?.state.name ?? target.login!;
        widget.notifier.post(
          InAppNotice(
            id: twitchWatchNoticeId(m.deviceId),
            kind: InAppNoticeKind.twitchChat,
            title: (l) => l.twitchRemoteReplyNotice(channel),
            body: (l) => device == null
                ? l.twitchRemoteReplyBodySome
                : l.twitchRemoteReplyBody(device),
            actionLabel: (l) => l.twitchRemoteChatOpen,
            onAction: (_) => widget.navigatorKey.currentState?.push(
              MaterialPageRoute<void>(
                builder: (_) => TwitchRemoteChatScreen(
                  controller: widget.controller,
                  deviceId: m.deviceId,
                ),
              ),
            ),
            duration: const Duration(minutes: 1),
          ),
        );
        return true;
      case twitchPlayLinkKind:
        widget.notifier.post(
          InAppNotice(
            id: 'twitch-play-${m.deviceId}',
            kind: InAppNoticeKind.twitchChat,
            title: (l) => device == null
                ? l.twitchRemotePlayNoticeSome
                : l.twitchRemotePlayNotice(device),
            body: (l) => target.login ?? l.twitchPlayerVod,
            actionLabel: (l) => l.twitchRemotePlayOpen,
            onAction: (_) {
              final context = widget.navigatorKey.currentContext;
              if (context != null) unawaited(playTwitch(context, target));
            },
            duration: const Duration(minutes: 1),
          ),
        );
        return true;
    }
    return false;
  }

  @override
  void dispose() {
    if (channelLinkToPhone == widget.controller.sendLink) {
      channelLinkToPhone = null;
    }
    _started?.cancel();
    _links?.cancel();
    _sent?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
