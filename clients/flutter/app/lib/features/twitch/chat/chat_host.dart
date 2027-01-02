// SPDX-License-Identifier: MPL-2.0
//
// The chat as the app opens it (TWI-024): the signed-in chat when the user
// is signed in to Twitch (EventSub; sending when the sign-in allows it),
// else the anonymous read-only chat; the panel wired to the active
// profile's chat settings and to sign-in.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' show CoreChatOptions;

import '../../../widgets/focusable.dart';
import '../../../widgets/k_window.dart';
import '../../../l10n/l10n.dart';
import '../../../platform/form_factor.dart';
import '../../../screens/twitch/twitch_play.dart' show showTwitchSignIn;
import '../../../services/app_services.dart';
import '../../../services/preferences.dart';
import '../../../twitch/core_twitch_backend.dart';
import '../../../widgets/k_overlays.dart';
import '../history/history_note.dart';
import '../history/history_settings_page.dart';
import '../history/history_talk.dart';
import 'chat_model.dart';
import 'chat_panel.dart';
import 'chat_settings.dart';
import 'core_chat_feed.dart';
import 'replay_feed.dart' show ReplayChatFeed;

/// The chat of [login]: made-up in the demo, signed-in when possible,
/// else anonymous.
Future<ChatFeed> openTwitchChatFeed(
  AppServices services,
  String login,
  CoreChatOptions options, {
  bool demo = false,
}) async {
  if (demo) return CoreChatFeed.demo(20, options);
  // TWI-053: the chat is kept in the history of the active profile.
  final history = await services.visibleHistory?.recorder();
  final backend = services.twitch.backend;
  if (backend is CoreTwitchBackend) {
    final signed = await backend.signedInChat(login, options, history: history);
    if (signed != null) return signed;
  }
  return CoreChatFeed.anonymous(login, options, history: history);
}

/// [TwitchChatPanel] with the app's settings: paused animations, the
/// active profile's chat settings, sign-in from the input. After a
/// sign-in [onReopen] asks the host to open the chat again (now signed
/// in, maybe allowed to send).
class TwitchAppChatPanel extends StatefulWidget {
  const TwitchAppChatPanel({
    super.key,
    required this.feed,
    this.onReopen,
    this.title,
    this.subtitle,
    this.actions = const [],
    this.showInput = true,
    this.missedMentions,
    this.onAddressed,
    this.links,
    this.linkCount = 0,
    this.remote = false,
  });

  /// [TwitchChatPanel.remote].
  final bool remote;

  final ChatFeed feed;
  final VoidCallback? onReopen;

  /// Passed to [TwitchChatPanel] (the VOD replay, TWI-016).
  final String? title;
  final String? subtitle;
  final List<Widget> actions;
  final bool showInput;

  /// Passed to [TwitchChatPanel]: mentions while the chat is hidden.
  final ValueNotifier<int>? missedMentions;
  final ValueChanged<ChatLine>? onAddressed;

  /// The links of the channel as a list beside the chat (TWI-037).
  final Widget? links;
  final int linkCount;

  @override
  State<TwitchAppChatPanel> createState() => _TwitchAppChatPanelState();
}

class _TwitchAppChatPanelState extends State<TwitchAppChatPanel> {
  ChatSettings? _settings;
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_load());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_offerChatUpgrade());
    });
  }

  /// Whether there is a conversation with [who]; a slow answer is a yes,
  /// the card of a viewer does not wait for it.
  Future<bool> _hasTalk(AppServices services, TalkWith who) async {
    try {
      final person = services.visibleHistory!
          .person(userId: who.userId, login: who.login)
          .then((p) => p != null);
      return await person.timeout(
        const Duration(milliseconds: 400),
        onTimeout: () => true,
      );
    } catch (e) {
      debugPrint('Chat history: $e');
      return true;
    }
  }

  /// BUG-108: one sign-in now covers chat. An account signed in before
  /// (without `user:write:chat`) is offered the upgrade once per device;
  /// after any answer only the quiet "Allow sending" in the input stays.
  /// Not on a TV (no input there).
  Future<void> _offerChatUpgrade() async {
    final feed = widget.feed;
    final services = Services.read(context);
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    if (feed.ownLogin == null ||
        feed.canSend ||
        tv ||
        !widget.showInput ||
        widget.onReopen == null ||
        !services.twitch.backend.canSignIn) {
      return;
    }
    final prefs = services.preferences;
    if (await prefs.read(Preferences.twitchChatUpgradeOffered) == 'true') {
      return;
    }
    await prefs.write(Preferences.twitchChatUpgradeOffered, 'true');
    if (!mounted) return;
    final l = context.l10n;
    final allow = await showKDialog<bool>(
      context: context,
      builder: (context) => KWindow(
        key: const ValueKey('twitch-chat-upgrade-dialog'),
        title: l.twitchChatUpgradeTitle,
        message: l.twitchChatUpgradeBody,
        actions: [
          KButton(
            key: const ValueKey('twitch-chat-upgrade-later'),
            onPressed: () => Navigator.of(context).pop(false),
            label: l.twitchChatUpgradeLater,
          ),
          KButton(
            key: const ValueKey('twitch-chat-upgrade-allow'),
            primary: true,
            onPressed: () => Navigator.of(context).pop(true),
            label: l.twitchChatUpgradeAllow,
          ),
        ],
      ),
    );
    if (allow == true && mounted) await _signIn(chat: true);
  }

  ChatSettingsStore? _store;

  Future<void> _load() async {
    final store = _store = Services.read(context).twitchChatSettings;
    // A profile switch reloads the store: follow it.
    store.current.addListener(_storeChanged);
    try {
      final s = await store.ensureLoaded();
      if (mounted) setState(() => _settings = s);
    } catch (e) {
      debugPrint('Twitch chat settings: $e');
    }
  }

  void _storeChanged() {
    final s = _store?.current.value;
    if (mounted && s != null && s != _settings) setState(() => _settings = s);
  }

  @override
  void dispose() {
    _store?.current.removeListener(_storeChanged);
    super.dispose();
  }

  Future<void> _signIn({required bool chat}) async {
    final account = await showTwitchSignIn(context, chat: chat);
    if (account != null && mounted) widget.onReopen?.call();
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    final canSignIn = services.twitch.backend.canSignIn;
    final history = services.visibleHistory != null;
    // Only what a signed-in chat records needs the note (TWI-053). The chat
    // of a recording does not know the account, and is recorded all the same.
    final account = services.twitch.account;
    final noted =
        history &&
        (widget.feed.ownLogin != null ||
            (widget.feed is ReplayChatFeed && account != null));
    return ValueListenableBuilder<bool>(
      valueListenable: services.twitchChatPauseAnimations,
      builder: (context, paused, _) => TwitchChatPanel(
        feed: widget.feed,
        pauseAnimations: paused || MediaQuery.disableAnimationsOf(context),
        onPauseAnimationsChanged: services.setTwitchChatPauseAnimations,
        settings: _settings,
        onSettingsChanged: (s) {
          _settings = s;
          unawaited(services.twitchChatSettings.save(s));
        },
        checkRule: coreChatRuleCheck,
        onSignIn: canSignIn && widget.onReopen != null
            ? () => _signIn(chat: true)
            : null,
        onAllowSending: canSignIn && widget.onReopen != null
            ? () => _signIn(chat: true)
            : null,
        // A TV has no keyboard: reading only.
        showInput: widget.showInput && !tv,
        title: widget.title,
        subtitle: widget.subtitle,
        actions: widget.actions,
        missedMentions: widget.missedMentions,
        onAddressed: widget.onAddressed,
        links: widget.links,
        linkCount: widget.linkCount,
        remote: widget.remote,
        notice: noted ? const HistoryNote() : null,
        accountLogin: account?.login,
        hasHistory: history ? (who) => _hasTalk(services, who) : null,
        onHistory: history
            ? (who) => openTwitchTalk(context, who, leavePlayer: true)
            : null,
        onHistorySettings: history
            ? () => openTwitchHistorySettings(context)
            : null,
      ),
    );
  }
}
