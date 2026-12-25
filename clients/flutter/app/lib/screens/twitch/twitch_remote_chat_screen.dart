// SPDX-License-Identifier: MPL-2.0
//
// The chat on the phone for a stream that plays on another device
// (TWI-038): header with the channel, its title and «на “ТВ”», the tabs
// «Чат | Ссылки канала» (TWI-037) and the input. The phone joins the chat
// by itself (anonymous to read, its own sign-in to write); the chat waits
// for the stream's latency so it does not run ahead of the TV (a switch in
// the header turns it off). When the TV moves to another channel the chat
// follows with a note; when the stream there ends, the chat stays.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../features/twitch/chat/chat_host.dart';
import '../../features/twitch/chat/delayed_feed.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../twitch/twitch_watch_remote.dart';
import '../../features/twitch/chat/chat_view.dart' show ChatOnPage;
import '../../shell/glass_nav_bar.dart' show BarBack;
import '../../theme/kinolune_theme.dart';
import '../../widgets/art_room.dart';
import '../../widgets/hero_scrim.dart' show textOnHero;
import '../../widgets/thing_row.dart' show RowButton;
import '../detail_actions.dart';
import '../detail_sections.dart' show DetailPageBody;
import 'stream_parts.dart';
import 'channel/channel_links.dart';
import 'twitch_chat_links.dart';
import 'twitch_player_screen.dart' show TwitchChatFactory, defaultTwitchChat;

/// The chat of the stream [deviceId] plays, on this phone.
class TwitchRemoteChatScreen extends StatefulWidget {
  const TwitchRemoteChatScreen({
    super.key,
    required this.controller,
    required this.deviceId,
    this.chat,
  });

  final TwitchWatchController controller;
  final String deviceId;

  /// The chat of a channel; [defaultTwitchChat] when null (tests: a fake).
  final TwitchChatFactory? chat;

  @override
  State<TwitchRemoteChatScreen> createState() => _TwitchRemoteChatScreenState();
}

class _TwitchRemoteChatScreenState extends State<TwitchRemoteChatScreen> {
  StreamSubscription<TwitchWatchChange>? _changes;
  DelayedChatFeed? _feed;
  String? _login;
  ChannelLinksData? _links;
  bool _ended = false;

  /// The chat waits for the TV's latency.
  bool _inStep = true;

  late String _deviceId = widget.deviceId;

  RemoteTwitchWatch? get _watch => widget.controller.of(_deviceId);

  @override
  void initState() {
    super.initState();
    _ended = _watch?.ended ?? true;
    _changes = widget.controller.changes
        .where((c) => c.deviceId == _deviceId)
        .listen(_onChange);
    widget.controller.addListener(_onController);
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  void _onController() {
    if (!mounted) return;
    final w = _watch;
    if (w == null) return;
    setState(() => _ended = w.ended);
    // Latency moves a little with every resend.
    final f = _feed;
    if (f != null && _inStep && !w.ended) f.delay = _latency(w);
  }

  Duration _latency(RemoteTwitchWatch w) =>
      Duration(milliseconds: w.state.latencyMs ?? 0);

  void _onChange(TwitchWatchChange c) {
    if (!mounted) return;
    final l = context.l10n;
    final device = _deviceName(l);
    switch (c) {
      case TwitchWatchSwitched(:final to):
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            key: const ValueKey('twitch-remote-switched'),
            content: Text(l.twitchRemoteChatSwitched(device, to.name)),
          ),
        );
        unawaited(_open());
      case TwitchWatchEnded():
        setState(() => _ended = true);
    }
  }

  String _deviceName(AppLocalizations l) =>
      _watch?.deviceName ?? l.twitchRemoteChatSomeDevice;

  Future<void> _open() async {
    final w = _watch;
    if (w == null || !mounted) return;
    final login = w.state.login;
    if (login == _login && _feed != null) return;
    _login = login;
    final old = _feed;
    setState(() {
      _feed = null;
      _links = null;
      _ended = w.ended;
    });
    old?.close();
    final inner = await (widget.chat ?? defaultTwitchChat)(context, login);
    if (!mounted || _login != login) {
      inner?.close();
      return;
    }
    if (inner == null) return;
    setState(() {
      final device = _deviceId;
      _feed = DelayedChatFeed(
        inner,
        delay: _inStep ? _latency(w) : Duration.zero,
        // TWI-039: the «Отправлено» bubble on the TV too.
        onSent: (text) =>
            unawaited(widget.controller.sendSent(login, text, to: device)),
      );
    });
    unawaited(_loadLinks(w.state));
  }

  Future<void> _loadLinks(TwitchWatchState s) async {
    String? description;
    try {
      description = Services.read(context).twitch
          .channelOf(s.login)
          .description;
    } catch (_) {
      // No Twitch service (tests): the panels alone.
    }
    // The device may play without a Twitch account and not know the id.
    final panels = await loadChannelPanels(
      s.userId ??
          await channelIdFromChat(
            () => mounted && _login == s.login ? _feed : null,
          ),
    );
    if (!mounted || _login != s.login) return;
    final data = ChannelLinksData.of(description, panels);
    if (twitchHasLinks(data)) setState(() => _links = data);
  }

  /// Another device's stream (several TVs play at once).
  void _pick(String deviceId) {
    if (deviceId == _deviceId) return;
    setState(() => _deviceId = deviceId);
    _login = null;
    unawaited(_open());
  }

  void _toggleStep() {
    final w = _watch;
    setState(() => _inStep = !_inStep);
    _feed?.delay = _inStep && w != null && !w.ended
        ? _latency(w)
        : Duration.zero;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    _changes?.cancel();
    _feed?.close();
    super.dispose();
  }

  /// The stream that is on the TV, for its light.
  String? _frame(BuildContext context) {
    final login = _login;
    if (login == null) return null;
    final twitch = Services.of(context).twitch;
    final channel = twitch.channelOf(login);
    return twitch.liveOf(channel)?.preview(640, 360) ?? channel.bannerUrl;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final w = _watch;
    final device = _deviceName(l);
    final feed = _feed;
    final streams = widget.controller.streams;
    // «Back» floats in the corner of a phone, in the bar elsewhere.
    final corner =
        !d.isTv &&
        BarBack.maybeOf(context) == null &&
        Navigator.of(context).canPop();
    final head = Padding(
      padding: EdgeInsets.fromLTRB(
        corner ? 72 : 16,
        MediaQuery.paddingOf(context).top + 8,
        12,
        4,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            Icon(Icons.tv_rounded, size: 20, color: textOnHero),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l.twitchRemoteChatOnDevice(device),
                key: const ValueKey('twitch-remote-chat-device-name'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.titleSmall?.copyWith(color: textOnHero),
              ),
            ),
            if (streams.length > 1)
              Builder(
                builder: (context) => RowButton(
                  key: const ValueKey('twitch-remote-chat-device'),
                  label: l.twitchRemoteChatPickDevice,
                  icon: Icons.unfold_more_rounded,
                  onPressed: () => unawaited(
                    showDetailMenu(
                      this.context,
                      label: l.twitchRemoteChatPickDevice,
                      anchor: boxOf(context),
                      sections: [
                        DetailMenuSection([
                          for (final s in streams)
                            DetailMenuEntry(
                              key: ValueKey(
                                'twitch-remote-chat-device-${s.deviceId}',
                              ),
                              icon: Icons.check_rounded,
                              selected: s.deviceId == _deviceId,
                              label:
                                  '${s.deviceName ?? l.twitchRemoteChatSomeDevice} · '
                                  '${s.state.name}',
                              onPick: () => _pick(s.deviceId),
                            ),
                        ]),
                      ],
                    ),
                  ),
                ),
              ),
            RowButton(
              key: const ValueKey('twitch-remote-chat-in-step'),
              label: _inStep
                  ? l.twitchRemoteChatInStepOn(device)
                  : l.twitchRemoteChatInStepOff,
              icon: _inStep ? Icons.sync_rounded : Icons.sync_disabled_rounded,
              onPressed: _toggleStep,
            ),
          ],
        ),
      ),
    );
    final page = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head,
        if (_ended)
          Padding(
            key: const ValueKey('twitch-remote-chat-ended'),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Text(
              l.twitchRemoteChatEnded(device),
              style: theme.bodyMedium?.copyWith(color: KColors.textSecondary),
            ),
          ),
        Expanded(
          child: feed == null
              ? const StreamWaiting()
              : TwitchAppChatPanel(
                  key: ObjectKey(feed),
                  feed: feed,
                  // The channel and its stream title head the chat; the line
                  // above says where it plays.
                  title: w?.state.name,
                  subtitle: w?.state.title,
                  links: twitchChatLinks(
                    _links,
                    'https://www.twitch.tv/${_login ?? ''}', // l10n-ignore
                  ),
                  linkCount: _links?.links.length ?? 0,
                ),
        ),
        SizedBox(height: MediaQuery.paddingOf(context).bottom),
      ],
    );
    return Scaffold(
      key: const ValueKey('twitch-remote-chat'),
      body: DetailPageBody(
        child: ChatOnPage(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // The stream on the TV lights the chat in the hand.
              if (!_ended)
                if (_frame(context) case final frame?)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: -MediaQuery.sizeOf(context).height * .3,
                    height: MediaQuery.sizeOf(context).height * .45,
                    child: ArtRoomSource(
                      backdropUrl: frame,
                      posterUrl: null,
                      seed: 'live-$_login',
                      child: const SizedBox.expand(),
                    ),
                  ),
              // Keyed: the light above comes and goes, the chat stays.
              Center(
                key: const ValueKey('twitch-remote-chat-page'),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: page,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
