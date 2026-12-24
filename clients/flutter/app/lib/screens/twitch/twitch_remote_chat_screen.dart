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
import '../../features/twitch/chat/chat_model.dart';
import '../../features/twitch/chat/delayed_feed.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../twitch/twitch_watch_remote.dart';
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
    if (TwitchChatWithLinks.hasLinks(data)) setState(() => _links = data);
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final w = _watch;
    final device = _deviceName(l);
    final feed = _feed;
    final ChatFeed? chatFeed = feed;
    return Scaffold(
      key: const ValueKey('twitch-remote-chat'),
      appBar: AppBar(
        title: Text(
          l.twitchRemoteChatOnDevice(device),
          key: const ValueKey('twitch-remote-chat-device-name'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium,
        ),
        actions: [
          if (widget.controller.streams.length > 1)
            PopupMenuButton<String>(
              key: const ValueKey('twitch-remote-chat-device'),
              tooltip: l.twitchRemoteChatPickDevice,
              icon: const Icon(Icons.tv),
              onSelected: _pick,
              itemBuilder: (context) => [
                for (final s in widget.controller.streams)
                  CheckedPopupMenuItem<String>(
                    key: ValueKey('twitch-remote-chat-device-${s.deviceId}'),
                    value: s.deviceId,
                    checked: s.deviceId == _deviceId,
                    child: Text(
                      '${s.deviceName ?? l.twitchRemoteChatSomeDevice} · '
                      '${s.state.name}',
                    ),
                  ),
              ],
            ),
          IconButton(
            key: const ValueKey('twitch-remote-chat-in-step'),
            tooltip: _inStep
                ? l.twitchRemoteChatInStepOn(device)
                : l.twitchRemoteChatInStepOff,
            isSelected: _inStep,
            icon: const Icon(Icons.sync_disabled),
            selectedIcon: const Icon(Icons.sync),
            onPressed: _toggleStep,
          ),
        ],
      ),
      body: Column(
        children: [
          if (_ended)
            Container(
              key: const ValueKey('twitch-remote-chat-ended'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              color: theme.colorScheme.surfaceContainerHighest,
              child: Text(l.twitchRemoteChatEnded(device)),
            ),
          Expanded(
            child: chatFeed == null
                ? const Center(child: CircularProgressIndicator())
                : TwitchChatWithLinks(
                    chat: KeyedSubtree(
                      key: ObjectKey(chatFeed),
                      child: TwitchAppChatPanel(
                        feed: chatFeed,
                        // The channel and its stream title head the chat;
                        // the bar above says where it plays.
                        title: w?.state.name,
                        subtitle: w?.state.title,
                      ),
                    ),
                    links: _links,
                    channelUrl:
                        'https://www.twitch.tv/${_login ?? ''}', // l10n-ignore
                  ),
          ),
        ],
      ),
    );
  }
}
