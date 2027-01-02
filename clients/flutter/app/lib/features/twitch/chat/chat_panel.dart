// SPDX-License-Identifier: MPL-2.0
//
// A chat panel (TWI-012): header with the channel, the read-only mark of
// the anonymous chat and the "pause animations" switch, above the list.
// The player (TWI-014) puts the same panel beside or over the video.
// TWI-024: chat settings (filters, highlights) of the active profile, the
// input with room modes and autocomplete, and line actions (mention,
// block). TWI-049: "Chat" and "Mentions" tabs, the viewer card on a tap
// and replies (from the card or the line actions).

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';
import 'package:pa_library/pa_library.dart' show RustLibrary;
import 'package:path_provider/path_provider.dart';

import '../../../l10n/l10n.dart';
import '../../../platform/form_factor.dart';
import '../../../screens/twitch/stream_parts.dart' show ChatShapes;
import '../../../screens/twitch/twitch_widgets.dart' show TwitchAccountAvatar;
import '../../../services/app_services.dart';
import '../../../theme/kinolune_theme.dart';
import '../history/history_talk.dart' show TalkWith;
import 'chat_controller.dart';
import 'chat_host.dart';
import 'chat_input.dart';
import 'chat_model.dart';
import 'chat_settings.dart';
import 'chat_settings_page.dart';
import 'chat_thread.dart';
import 'chat_view.dart';
import 'chat_viewer_card.dart';
import 'core_chat_feed.dart';
import 'sent_bubble.dart';
import '../../../screens/detail_sections.dart' show DetailPageBody;
import '../../../shell/glass_nav_bar.dart' show BarBack;
import '../../../widgets/art_room.dart';
import '../../../widgets/glass_pill.dart' show FilterPill;
import '../../../widgets/long_press_menu.dart';
import '../../../widgets/thing_row.dart' show RowButton;

/// Lines kept per form factor (research 06 §3.3: 500–1000; TV shows
/// fewer and thins the flow).
int chatCapacityFor(FormFactor f) => f == FormFactor.tv ? 150 : 500;

/// TV thinning: lines per second (`+N` for the rest).
int? chatRateLimitFor(FormFactor f) => f == FormFactor.tv ? 8 : null;

/// Chat options of the core for this device.
Future<CoreChatOptions> chatOptions(
  BuildContext context, {
  required bool animate,
  bool thirdPartyEmotes = true,
}) async {
  final dpr = MediaQuery.devicePixelRatioOf(context);
  final cache = await getApplicationCacheDirectory();
  return CoreChatOptions(
    cacheDir: cache.path,
    devicePixelRatio: dpr,
    dark: true,
    animate: animate,
    flushMs: 0,
    thirdPartyEmotes: thirdPartyEmotes,
  );
}

/// The core's check of a word rule (the regex engine that filters).
String? coreChatRuleCheck(ChatWordRule r) => checkChatWordRule(
  rule: CoreChatWordRule(
    pattern: r.pattern,
    regex: r.regex,
    hideMessage: r.hide,
  ),
);

/// Header + list (+ input) for [feed]. Owns the controller and closes the
/// feed.
class TwitchChatPanel extends StatefulWidget {
  const TwitchChatPanel({
    super.key,
    required this.feed,
    this.pauseAnimations,
    this.onPauseAnimationsChanged,
    this.settings,
    this.onSettingsChanged,
    this.checkRule,
    this.onSignIn,
    this.onAllowSending,
    this.showInput = true,
    this.title,
    this.subtitle,
    this.actions = const [],
    this.avatarLookup,
    this.missedMentions,
    this.onAddressed,
    this.links,
    this.linkCount = 0,
    this.onHistory,
    this.hasHistory,
    this.accountLogin,
    this.onHistorySettings,
    this.notice,
    this.remote = false,
  });

  /// [TwitchChatView.remote].
  final bool remote;

  final ChatFeed feed;

  /// «Ссылки канала» (TWI-037) as the last of the lists over the chat; null:
  /// none. The chat stays alive under it.
  final Widget? links;
  final int linkCount;

  /// Opens the whole conversation with somebody (TWI-053); null: no
  /// history.
  final ValueChanged<TalkWith>? onHistory;

  /// Whether there is a conversation with somebody: [onHistory] is offered
  /// only then. Null: always.
  final Future<bool> Function(TalkWith who)? hasHistory;

  /// The signed-in user, for a feed that does not know them (the chat of a
  /// recording).
  final String? accountLogin;

  /// Opens the settings of the history from the chat settings.
  final VoidCallback? onHistorySettings;

  /// Under the header (the note of the history, TWI-053).
  final Widget? notice;

  /// Avatar url of a viewer for the viewer card (TWI-049); null: the
  /// app's Twitch service when signed in, else the initial letter.
  final ChatAvatarLookup? avatarLookup;

  /// Mentions that came while the chat was hidden (its tickers are off,
  /// TWI-052); 0 once it is shown.
  final ValueNotifier<int>? missedMentions;

  /// Somebody answered or named the user while the chat was hidden.
  final ValueChanged<ChatLine>? onAddressed;

  /// Header text in place of `Чат: <channel>` (the VOD replay, TWI-016).
  final String? title;

  /// Line under the title in place of the read-only mark.
  final String? subtitle;

  /// Buttons of the header before the settings (the replay's delay).
  final List<Widget> actions;

  /// Explicit setting; `null` follows the system's reduce motion.
  final bool? pauseAnimations;
  final ValueChanged<bool>? onPauseAnimationsChanged;

  /// Viewer settings of the active profile (TWI-024); null: none yet.
  final ChatSettings? settings;

  /// Saves edited settings; null hides the settings button and "Block".
  final ValueChanged<ChatSettings>? onSettingsChanged;

  /// Checks a word rule in the settings (the core's regex engine).
  final ChatRuleCheck? checkRule;

  /// Signed out: sign in from the input.
  final VoidCallback? onSignIn;

  /// Signed in without the write permission: sign in again allowing it.
  final VoidCallback? onAllowSending;

  /// The input under the list (TV hides it: no keyboard).
  final bool showInput;

  @override
  State<TwitchChatPanel> createState() => _TwitchChatPanelState();
}

class _TwitchChatPanelState extends State<TwitchChatPanel> {
  /// The signed-in user's avatar at the input (TWI-032); null outside the
  /// app (the chat bench) or signed out.
  Widget? _ownAvatar(BuildContext context, {double size = 24}) {
    final twitch = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier
        ?.twitch;
    if (twitch == null || twitch.account == null) return null;
    return ListenableBuilder(
      listenable: twitch,
      builder: (context, _) {
        final a = twitch.account;
        if (a == null) return const SizedBox.shrink();
        final name = twitch.accountName ?? a.login;
        return Tooltip(
          message: name,
          child: TwitchAccountAvatar(
            login: a.login,
            name: name,
            url: twitch.accountProfile?.avatarUrl,
            size: size,
          ),
        );
      },
    );
  }

  ChatController? _controller;
  final _input = GlobalKey<TwitchChatInputState>();

  /// 0: the chat, 1: the mentions (TWI-049), 2: the channel's links.
  var _tab = 0;
  final _avatars = <String, Future<String?>>{};

  /// Avatar urls through the app's Twitch service (Helix `users`), once
  /// per viewer.
  ChatAvatarLookup? get _avatarLookup {
    if (widget.avatarLookup case final f?) return f;
    final twitch = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier
        ?.twitch;
    if (twitch == null || twitch.account == null) return null;
    return (id) => _avatars[id] ??= twitch.backend
        .users(ids: [id])
        .then((u) => u.isEmpty ? null : u.first.avatarUrl);
  }

  bool get _canMention => widget.showInput && widget.feed.canSend;

  void _reply(ChatLine line) {
    _controller!.replyTo(line);
    _input.currentState?.focusField();
  }

  void _mention(ChatLine line) =>
      _input.currentState?.mention(line.mentionName);

  /// "Hide for me": saved in the profile's block list when there is one,
  /// otherwise for this session.
  void _hide(ChatLine line) {
    if (widget.onSettingsChanged != null) {
      _save(_controller!.settings.block(line.login));
    } else {
      _controller!.hideUser(line.login);
    }
  }

  Future<void> _lineTap(ChatLine line) async {
    final who = await _talkOf(line);
    if (!mounted) return;
    final picked = await showChatViewerCard(
      context,
      controller: _controller!,
      line: line,
      canSend: _canMention,
      canHistory: who != null,
      avatar: _avatarLookup,
    );
    if (!mounted) return;
    switch (picked) {
      case ChatViewerAction.reply:
        _setTab(0);
        _reply(line);
      case ChatViewerAction.mention:
        _setTab(0);
        _mention(line);
      case ChatViewerAction.thread:
        await _thread(line);
      case ChatViewerAction.history:
        _history(line);
      case ChatViewerAction.hide:
        _hide(line);
      case null:
    }
  }

  /// The other side of [line]: its author; of an own line, whom it answers.
  TalkWith? _talkWith(ChatLine line) {
    final own = (widget.feed.ownLogin ?? widget.accountLogin)?.toLowerCase();
    if (line.login.isNotEmpty && line.login.toLowerCase() != own) {
      return (
        userId: line.userId,
        login: line.login,
        name: line.displayName.isEmpty ? line.login : line.displayName,
      );
    }
    final parent = line.replyParentLogin;
    if (parent == null || parent.isEmpty || parent.toLowerCase() == own) {
      return null;
    }
    return (userId: '', login: parent, name: line.replyTo ?? parent);
  }

  /// [_talkWith] when there is something to open.
  Future<TalkWith?> _talkOf(ChatLine line) async {
    final who = widget.onHistory == null ? null : _talkWith(line);
    if (who == null) return null;
    return await widget.hasHistory?.call(who) ?? true ? who : null;
  }

  void _history(ChatLine line) {
    if (_talkWith(line) case final who?) widget.onHistory?.call(who);
  }

  /// The thread of [line]; "Reply" there answers its first line.
  Future<void> _thread(ChatLine line) async {
    final who = await _talkOf(line);
    if (!mounted) return;
    final answer = await showChatThread(
      context,
      controller: _controller!,
      line: line,
      canSend: _canMention,
      pauseAnimations:
          widget.pauseAnimations ?? MediaQuery.disableAnimationsOf(context),
      historyName: who?.name,
      onHistory: who == null
          ? null
          : () {
              if (mounted) widget.onHistory?.call(who);
            },
    );
    if (answer == null || !mounted) return;
    _setTab(0);
    _reply(answer);
  }

  void _setTab(int tab) {
    if (_tab == tab) return;
    setState(() => _tab = tab);
    if (tab == 1) _controller!.markMentionsRead();
  }

  /// On screen: a hidden chat keeps its lines with its tickers off.
  var _shown = true;

  /// [ChatController.mentionTotal] when the chat was last on screen.
  var _seenMentions = 0;

  void _controllerChanged() {
    final c = _controller!;
    if (_shown) _seenMentions = c.mentionTotal;
    if (_shown && _tab == 1 && c.unreadMentions > 0) {
      scheduleMicrotask(() {
        if (mounted && _shown && _tab == 1) _controller?.markMentionsRead();
      });
    }
    _countMissed();
  }

  void _countMissed() {
    final c = _controller!;
    _seenMentions = math.min(_seenMentions, c.mentionTotal);
    final missed = c.mentionTotal - _seenMentions;
    final counter = widget.missedMentions;
    final before = counter?.value ?? 0;
    if (counter == null || missed == before) return;
    final last = c.mentions.lastOrNull;
    // Not during a build: the player listens.
    scheduleMicrotask(() {
      if (!mounted) return;
      counter.value = missed;
      if (missed > before &&
          last != null &&
          last.addresses(widget.feed.ownLogin)) {
        widget.onAddressed?.call(last);
      }
    });
  }

  final _bubbles = SentBubbleOverlay();
  final _emoteImages = <String, ImageProvider>{};

  /// The "Sent" bubble (TWI-039): only after Twitch posted the message
  /// (`is_sent=true`); a dropped one gets the "!" variant with the reason.
  void _sendResult(String text, ChatSendResult result) {
    if (!mounted) return;
    final c = _controller!;
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    final data = switch (result) {
      ChatSent() => SentBubbleData(
        kind: SentBubbleKind.sent,
        pieces: sentPieces(text, widget.feed.emotes, (key) {
          final img = c.image(key);
          if (img == null) return null;
          return _emoteImages[key] ??= FileImage(File(img.path));
        }),
        avatar: _ownAvatar(context, size: tv ? 32 : 24),
      ),
      ChatDropped(:final code, :final message) => SentBubbleData(
        kind: SentBubbleKind.dropped,
        reason: chatDropText(context.l10n, code, message),
        avatar: _ownAvatar(context, size: tv ? 32 : 24),
      ),
      ChatSendFailed() => null,
    };
    if (data != null) _bubbles.show(context, data);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller == null) {
      final f = FormFactorScope.of(context);
      _controller = ChatController(
        widget.feed,
        capacity: chatCapacityFor(f),
        maxLinesPerSecond: chatRateLimitFor(f),
      );
      _controller!.addListener(_controllerChanged);
      final s = widget.settings;
      if (s != null) _controller!.applySettings(s);
    }
    final shown = TickerMode.valuesOf(context).enabled;
    if (shown != _shown) {
      _shown = shown;
      _controllerChanged();
    }
  }

  @override
  void didUpdateWidget(TwitchChatPanel old) {
    super.didUpdateWidget(old);
    final s = widget.settings;
    if (s != null && s != old.settings && s != _controller?.settings) {
      _controller?.applySettings(s);
    }
  }

  void _save(ChatSettings s) {
    _controller?.applySettings(s);
    widget.onSettingsChanged?.call(s);
  }

  Future<void> _openSettings() async {
    final c = _controller!;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TwitchChatSettingsPage(
          settings: c.settings,
          onChanged: _save,
          checkRule: widget.checkRule,
          skippedRules: c.filterErrors.length,
          onHistory: widget.onHistorySettings,
        ),
      ),
    );
  }

  Future<void> _lineActions(ChatLine line) async {
    final l = context.l10n;
    final canBlock = widget.onSettingsChanged != null;
    final canMention = _canMention;
    final hasThread = _controller!.threadOf(line).length > 1;
    final who = await _talkOf(line);
    if (!mounted) return;
    if (!canBlock && !canMention && !hasThread && who == null) return;
    final name = line.displayName.isEmpty ? line.login : line.displayName;
    LongPressMenuAction<String> entry(
      String value,
      IconData icon,
      String label, {
      bool red = false,
    }) => LongPressMenuAction(
      value: value,
      key: ValueKey('twitch-chat-action-$value'),
      icon: icon,
      label: label,
      destructive: red,
    );
    final picked = await showLongPressMenu<String>(
      context,
      label: name,
      sectionTitles: [name],
      sections: [
        [
          if (canMention) ...[
            entry('reply', Icons.reply_rounded, l.twitchChatUxReply),
            entry(
              'mention',
              Icons.alternate_email_rounded,
              l.twitchChatUxMention,
            ),
          ],
          if (hasThread)
            entry('thread', Icons.forum_outlined, l.twitchChatThreadOpen),
          if (who != null)
            entry(
              'history',
              Icons.history_rounded,
              l.twitchHistoryWith(who.name),
            ),
        ],
        [
          if (canBlock)
            entry(
              'block',
              Icons.block_rounded,
              l.twitchChatBlockUser(name),
              red: true,
            ),
        ],
      ],
    );
    if (!mounted) return;
    switch (picked) {
      case 'reply':
        _setTab(0);
        _reply(line);
      case 'mention':
        _setTab(0);
        _mention(line);
      case 'thread':
        await _thread(line);
      case 'history':
        _history(line);
      case 'block':
        _save(_controller!.settings.block(line.login));
    }
  }

  @override
  void dispose() {
    _bubbles.dispose();
    _controller?.removeListener(_controllerChanged);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final paused =
        widget.pauseAnimations ?? MediaQuery.disableAnimationsOf(context);
    final toggle = widget.onPauseAnimationsChanged;
    final style = ChatStyle.of(context);
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.title ?? l.twitchChatTitle(widget.feed.channel),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (widget.subtitle != null || !widget.feed.canSend)
          Text(
            widget.subtitle ?? l.twitchChatReadOnly,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: d.type.caption,
              color: KColors.textSecondary,
            ),
          ),
      ],
    );
    final buttons = [
      ...widget.actions,
      if (toggle != null)
        RowButton(
          key: const ValueKey('twitch-chat-pause'),
          label: paused
              ? l.twitchChatPlayAnimations
              : l.twitchChatPauseAnimations,
          // Not a ring: that says «loading» in this app.
          icon: paused ? Icons.gif_box_outlined : Icons.gif_box_rounded,
          onPressed: () => toggle(!paused),
        ),
      if (widget.onSettingsChanged != null)
        RowButton(
          key: const ValueKey('twitch-chat-settings'),
          label: l.twitchChatSettings,
          icon: Icons.tune_rounded,
          onPressed: _openSettings,
        ),
    ];
    final header = Padding(
      padding: EdgeInsets.fromLTRB(
        style.padding.left,
        d.gap / 3,
        style.padding.right - 6,
        d.gap / 4,
      ),
      // The column of a TV is narrow and its buttons are large: they stand
      // under the name of the channel.
      child: d.isTv && buttons.length > 1
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                words,
                SizedBox(height: d.gap / 4),
                Row(children: buttons),
              ],
            )
          : Row(
              children: [
                Expanded(child: words),
                ...buttons,
              ],
            ),
    );
    final c = _controller!;
    final chat = TwitchChatView(
      controller: c,
      pauseAnimations: paused,
      onLineAction: _lineActions,
      onLineTap: _lineTap,
      onThreadTap: _thread,
      remote: widget.remote,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        ?widget.notice,
        // The tabs appear once mentions are possible: signed in, a
        // highlight word, or a mention already came.
        ListenableBuilder(
          listenable: c,
          builder: (context, _) {
            final mentions =
                widget.feed.ownLogin != null ||
                c.settings.highlightKeywords.isNotEmpty ||
                c.mentions.isNotEmpty;
            return mentions || widget.links != null
                ? _Tabs(
                    tab: _tab,
                    mentions: mentions,
                    unread: c.unreadMentions,
                    links: widget.links == null ? null : widget.linkCount,
                    onChanged: _setTab,
                  )
                : const SizedBox.shrink();
          },
        ),
        Expanded(
          child: Stack(
            children: [
              // The chat keeps its place and pause under the mentions.
              Positioned.fill(
                // Under another list nothing in it has to move.
                child: TickerMode(
                  enabled: _tab == 0,
                  child: Offstage(
                    offstage: _tab != 0,
                    child: ExcludeFocus(excluding: _tab != 0, child: chat),
                  ),
                ),
              ),
              if (_tab == 1)
                Positioned.fill(
                  child: TwitchChatView(
                    key: const ValueKey('twitch-chat-mentions'),
                    controller: c,
                    pauseAnimations: paused,
                    mentionsOnly: true,
                    remote: widget.remote,
                    onLineAction: _lineActions,
                    onLineTap: _lineTap,
                    onThreadTap: _thread,
                  ),
                ),
              if (_tab == 2)
                Positioned.fill(
                  child: SingleChildScrollView(
                    key: const ValueKey('twitch-side-links'),
                    padding: EdgeInsets.fromLTRB(
                      style.padding.left - 6,
                      4,
                      style.padding.right - 6,
                      24,
                    ),
                    child: widget.links,
                  ),
                ),
            ],
          ),
        ),
        if (widget.showInput && _tab != 2)
          TwitchChatInput(
            key: _input,
            controller: _controller!,
            onSignIn: widget.onSignIn,
            onAllowSending: widget.onAllowSending,
            ownAvatar: _ownAvatar(context),
            onSendResult: _sendResult,
          ),
      ],
    );
  }
}

/// "Chat", "Mentions (N)" (TWI-049) and the links of the channel over the
/// list.
class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.tab,
    required this.mentions,
    required this.unread,
    required this.links,
    required this.onChanged,
  });

  final int tab;
  final bool mentions;
  final int unread;

  /// How many links the channel has; null: no such list.
  final int? links;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final style = ChatStyle.of(context);
    Widget item(int i, String text, Key key, {String? said}) => FilterPill(
      key: key,
      label: text,
      semanticLabel: said,
      selected: tab == i,
      onTap: () => onChanged(i),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.fromLTRB(
        style.padding.left,
        2,
        style.padding.right,
        8,
      ),
      child: Row(
        spacing: 6,
        children: [
          item(0, l.twitchChatUxTabChat, const ValueKey('twitch-chat-tab-all')),
          if (mentions)
            item(
              1,
              unread > 0
                  ? l.twitchChatUxTabMentionsUnread(unread)
                  : l.twitchChatUxTabMentions,
              const ValueKey('twitch-chat-tab-mentions'),
            ),
          if (links case final n?)
            item(
              2,
              n > 0 ? '${l.twitchLinksTab} · $n' : l.twitchLinksTab,
              const ValueKey('twitch-side-tab-links'),
              said: l.twitchLinksTabCount(n),
            ),
        ],
      ),
    );
  }
}

/// Full-screen read-only chat of [channel] over the core. "Pause animated
/// emotes" is the app setting (Settings → Twitch) or the system's reduce
/// motion; when it is on at start the core fetches still images only.
class TwitchChatPage extends StatefulWidget {
  const TwitchChatPage({super.key, required this.channel, this.demoRate});

  final String channel;

  /// Made-up chat at this rate instead of Twitch (demo mode).
  final int? demoRate;

  @override
  State<TwitchChatPage> createState() => _TwitchChatPageState();
}

class _TwitchChatPageState extends State<TwitchChatPage> {
  ChatFeed? _feed;
  Object? _error;
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _start();
  }

  bool _paused(bool setting) =>
      setting || MediaQuery.disableAnimationsOf(context);

  Future<void> _start() async {
    final services = Services.read(context);
    final setting = services.twitchChatPauseAnimations.value;
    try {
      await RustLibrary.ensureInitialized();
      if (!mounted) return;
      final options = await chatOptions(context, animate: !_paused(setting));
      final rate = widget.demoRate;
      final feed = rate != null
          ? CoreChatFeed.demo(rate, options)
          : await openTwitchChatFeed(services, widget.channel, options);
      if (!mounted) {
        feed.close();
        return;
      }
      setState(() => _feed = feed);
    } catch (e) {
      debugPrint('Twitch chat: $e');
      if (mounted) setState(() => _error = e);
    }
  }

  /// After a sign-in: the same channel, now signed in.
  /// The old panel's controller closes the old feed.
  void _reopen() {
    setState(() => _feed = null);
    _start();
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    final d = KDensity.of(context);
    final twitch = Services.of(context).twitch;
    final live = twitch.liveOf(twitch.channelOf(widget.channel));
    final barBack = BarBack.maybeOf(context) != null;
    final page = Padding(
      padding: EdgeInsets.only(
        // «Back» of a phone floats in the corner over the page.
        top: MediaQuery.paddingOf(context).top + (barBack || d.isTv ? 8 : 58),
        // The light round the chat stays on the screen of a TV.
        bottom: MediaQuery.paddingOf(context).bottom + (d.isTv ? 20 : 0),
      ),
      child: Center(
        child: ConstrainedBox(
          // A line of the chat stays readable on a wide window.
          constraints: const BoxConstraints(maxWidth: 760),
          child: feed != null
              ? TwitchAppChatPanel(
                  key: ObjectKey(feed),
                  feed: feed,
                  onReopen: widget.demoRate == null ? _reopen : null,
                  remote: d.isTv,
                )
              : _error == null
              ? const ChatShapes()
              : Center(
                  child: Text(
                    context.l10n.twitchChatDisconnected,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
        ),
      ),
    );
    return Scaffold(
      body: FocusScope(
        child: DetailPageBody(
          child: ChatOnPage(
            child: live == null
                ? page
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      // The stream lights its chat.
                      Positioned(
                        left: 0,
                        right: 0,
                        top: -MediaQuery.sizeOf(context).height * .3,
                        height: MediaQuery.sizeOf(context).height * .45,
                        child: ArtRoomSource(
                          backdropUrl: live.preview(640, 360),
                          posterUrl: null,
                          seed: 'live-${live.login}',
                          child: const SizedBox.expand(),
                        ),
                      ),
                      page,
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
