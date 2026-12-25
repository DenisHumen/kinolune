// SPDX-License-Identifier: MPL-2.0
//
// The chat input (TWI-024, research 06 §3.3): enabled only when the feed
// can send (signed in with `user:write:chat`); a strip of room modes
// (slow, subscribers-, emote-, followers-only, unique) above it; @-mention
// autocomplete from recent chatters and emote autocomplete (`:code`, Tab)
// from the channel and global sets; a slow-mode countdown after a message;
// Twitch's reasons for a dropped message in the user's language.
// TWI-049: a reply bar ("Replying to @name: …", Esc or × cancels) above
// the field; the message then goes out as a reply to that line.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../../l10n/l10n.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../widgets/focusable.dart';
import '../../../widgets/named_field.dart';
import '../../../widgets/thing_row.dart' show RowButton;
import 'chat_autocomplete.dart';
import 'chat_controller.dart';
import 'chat_model.dart';
import 'chat_view.dart';

/// Twitch's limit.
const kChatMaxChars = 500;

/// Input and room-mode strip under the chat list.
class TwitchChatInput extends StatefulWidget {
  const TwitchChatInput({
    super.key,
    required this.controller,
    this.onSignIn,
    this.onAllowSending,
    this.ownAvatar,
    this.onSendResult,
  });

  final ChatController controller;

  /// Every answer to a send with its text (the "Sent" bubble, TWI-039).
  final void Function(String text, ChatSendResult result)? onSendResult;

  /// The sender's own avatar before the field (TWI-032); null: none.
  final Widget? ownAvatar;

  /// Signed out: the "Sign in" button (hidden when null).
  final VoidCallback? onSignIn;

  /// Signed in without the write permission: "Allow sending".
  final VoidCallback? onAllowSending;

  @override
  State<TwitchChatInput> createState() => TwitchChatInputState();
}

class TwitchChatInputState extends State<TwitchChatInput> {
  final _text = TextEditingController();
  late final _focus = FocusNode(onKeyEvent: _onKey);
  List<ChatSuggestion> _suggestions = const [];
  CompletionQuery? _query;
  var _selected = 0;
  var _sending = false;
  String? _error;
  var _wait = 0;
  Timer? _timer;

  ChatController get _c => widget.controller;
  ChatFeed get _feed => _c.feed;

  /// Seconds left before the next message (slow mode).
  int get waitSeconds => _wait;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    _text.addListener(_typed);
  }

  @override
  void didUpdateWidget(TwitchChatInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      _c.addListener(_changed);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _c.removeListener(_changed);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  ChatRoomModes _modes = const ChatRoomModes();
  ChatLine? _reply;

  void _changed() {
    if (_c.roomModes != _modes || !identical(_c.replyTarget, _reply)) {
      setState(() {
        _modes = _c.roomModes;
        _reply = _c.replyTarget;
      });
    }
  }

  /// Puts the cursor into the field (after "Reply").
  void focusField() => _focus.requestFocus();

  /// Puts `@name ` into the input (the "Mention" action on a line).
  void mention(String name) {
    final t = _text.text;
    final add = '@$name ';
    final next = t.isEmpty || t.endsWith(' ') ? '$t$add' : '$t $add';
    _text.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _focus.requestFocus();
  }

  void _typed() {
    final sel = _text.selection;
    final q = sel.isCollapsed ? completionAt(_text.text, sel.baseOffset) : null;
    final s = q == null ? const <ChatSuggestion>[] : _suggest(q);
    if (_error != null || s.isNotEmpty || _suggestions.isNotEmpty) {
      setState(() {
        _error = null;
        _query = q;
        _suggestions = s;
        _selected = 0;
      });
    }
  }

  List<ChatSuggestion> _suggest(CompletionQuery q) =>
      suggestionsFor(q, chatters: _c.recentChatters, emotes: _feed.emotes);

  void _accept(ChatSuggestion s, [CompletionQuery? query]) {
    final q = query ?? _query;
    if (q == null) return;
    _text.value = applySuggestion(_text.value, q, s);
    setState(() {
      _suggestions = const [];
      _query = null;
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.tab) {
      if (_suggestions.isNotEmpty) {
        _accept(_suggestions[_selected]);
        return KeyEventResult.handled;
      }
      final sel = _text.selection;
      final q = sel.isCollapsed
          ? completionAt(_text.text, sel.baseOffset, tab: true)
          : null;
      final s = q == null ? const <ChatSuggestion>[] : _suggest(q);
      if (s.isNotEmpty) {
        _accept(s.first, q);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_suggestions.isEmpty) {
      if (k == LogicalKeyboardKey.escape && _c.replyTarget != null) {
        _c.cancelReply();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp) {
      final d = k == LogicalKeyboardKey.arrowDown ? 1 : -1;
      setState(() {
        _selected = (_selected + d) % _suggestions.length;
      });
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape) {
      setState(() => _suggestions = const []);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool get _ownChannel =>
      _feed.ownLogin?.toLowerCase() == _feed.channel.toLowerCase();

  Future<void> _send() async {
    if (_suggestions.isNotEmpty) {
      _accept(_suggestions[_selected]);
      return;
    }
    final text = _text.text.trim();
    if (text.isEmpty || _sending || _wait > 0 || !_feed.canSend) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    final l = context.l10n;
    final reply = _c.replyTarget;
    final result = await _feed.send(text, replyTo: reply?.id);
    if (!mounted) return;
    widget.onSendResult?.call(text, result);
    if (result is ChatSent && identical(_c.replyTarget, reply)) {
      _c.cancelReply();
    }
    setState(() {
      _sending = false;
      switch (result) {
        case ChatSent():
          _text.clear();
          final slow = _c.roomModes.slowSeconds;
          if (slow > 0 && !_ownChannel) _startWait(slow);
        case ChatDropped(:final code, :final message):
          _error = chatDropText(l, code, message);
          if (code == 'msg_slowmode' && _c.roomModes.slowSeconds > 0) {
            _startWait(_c.roomModes.slowSeconds);
          }
        case ChatSendFailed(:final error):
          _error = switch (error) {
            ChatSendError.signedOut ||
            ChatSendError.readOnly => l.twitchChatSignInAgain,
            _ => l.twitchChatSendFailed,
          };
      }
    });
    _focus.requestFocus();
  }

  void _startWait(int seconds) {
    _timer?.cancel();
    _wait = seconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _wait--);
      if (_wait <= 0) t.cancel();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final style = ChatStyle.of(context);
    final small = style.body.copyWith(
      fontSize: style.fontSize * .85,
      color: style.secondary,
    );
    final modes = _modeTexts(l, _c.roomModes);
    final children = <Widget>[];
    if (modes.isNotEmpty) {
      children.add(
        Padding(
          key: const ValueKey('twitch-chat-modes'),
          padding: style.padding.add(
            EdgeInsets.symmetric(vertical: style.lineGap),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: style.fontSize * 1.1,
                color: style.secondary,
              ),
              SizedBox(width: style.fontSize * .5),
              Expanded(child: Text(modes.join(' · '), style: small)),
            ],
          ),
        ),
      );
    }
    if (_suggestions.isNotEmpty) {
      children.add(_suggestionList(style));
    }
    final reply = _c.replyTarget;
    if (reply != null && _feed.canSend) {
      children.add(_replyBar(l, style, small, reply));
    }
    children.add(
      Padding(
        padding: style.padding.add(
          EdgeInsets.symmetric(vertical: style.lineGap),
        ),
        child: _feed.canSend ? _field(l, style) : _disabled(l, small),
      ),
    );
    final notice = _error ?? (_wait > 0 ? l.twitchChatSlowWait(_wait) : null);
    if (notice != null) {
      children.add(
        Padding(
          padding: style.padding.add(EdgeInsets.only(bottom: style.lineGap)),
          child: Text(
            notice,
            key: const ValueKey('twitch-chat-input-notice'),
            style: small.copyWith(
              color: _error != null ? KColors.statusWarning : style.secondary,
            ),
          ),
        ),
      );
    }
    return ColoredBox(
      color: style.fill,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _replyBar(
    AppLocalizations l,
    ChatStyle style,
    TextStyle small,
    ChatLine reply,
  ) {
    final name = reply.displayName.isEmpty ? reply.login : reply.displayName;
    final text = reply.plainText;
    return Container(
      key: const ValueKey('twitch-chat-reply-bar'),
      margin: style.padding,
      decoration: BoxDecoration(
        color: KColors.overlay(.09),
        borderRadius: BorderRadius.circular(style.fontSize),
      ),
      padding: EdgeInsetsDirectional.only(
        start: style.padding.left,
        top: style.lineGap / 2,
        bottom: style.lineGap / 2,
      ),
      child: Row(
        children: [
          Icon(
            Icons.reply_rounded,
            size: style.fontSize * 1.1,
            color: style.text,
          ),
          SizedBox(width: style.fontSize * .4),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: l.twitchChatUxReplyingTo),
                  TextSpan(
                    text: ' @$name',
                    style: TextStyle(
                      color: style.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (text.isNotEmpty) TextSpan(text: ': $text'),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: small,
            ),
          ),
          RowButton(
            key: const ValueKey('twitch-chat-reply-cancel'),
            label: l.twitchChatUxCancelReply,
            icon: Icons.close_rounded,
            onPressed: _c.cancelReply,
          ),
        ],
      ),
    );
  }

  Widget _disabled(AppLocalizations l, TextStyle small) {
    final signedIn = _feed.ownLogin != null;
    final action = signedIn ? widget.onAllowSending : widget.onSignIn;
    return Row(
      children: [
        Expanded(
          child: Text(
            signedIn ? l.twitchChatSendingOff : l.twitchChatSignInToChat,
            style: small,
          ),
        ),
        if (action != null)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 12),
            child: KButton(
              onPressed: action,
              label: signedIn ? l.twitchChatAllowSending : l.twitchChatSignIn,
            ),
          ),
      ],
    );
  }

  Widget _field(AppLocalizations l, ChatStyle style) {
    final blocked = _sending || _wait > 0;
    return Row(
      children: [
        if (widget.ownAvatar case final avatar?) ...[
          avatar,
          const SizedBox(width: 8),
        ],
        Expanded(
          child: NamedField(
            name: l.twitchChatInputHint,
            controller: _text,
            child: TextField(
              key: const ValueKey('twitch-chat-input'),
              controller: _text,
              focusNode: _focus,
              maxLength: kChatMaxChars,
              maxLengthEnforcement: MaxLengthEnforcement.enforced,
              buildCounter:
                  (
                    _, {
                    required currentLength,
                    required isFocused,
                    maxLength,
                  }) => currentLength > kChatMaxChars - 100
                  ? Text('$currentLength/$maxLength')
                  : null,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              style: style.body,
              decoration: _capsule(context, l, blocked),
            ),
          ),
        ),
      ],
    );
  }

  /// The field and «Send» are one capsule.
  InputDecoration _capsule(
    BuildContext context,
    AppLocalizations l,
    bool blocked,
  ) {
    OutlineInputBorder line(Color c) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(24),
      borderSide: BorderSide(color: c),
    );
    return InputDecoration(
      hintText: l.twitchChatInputHint,
      isDense: true,
      filled: true,
      fillColor: KColors.overlay(.09),
      contentPadding: const EdgeInsetsDirectional.fromSTEB(18, 13, 0, 13),
      border: line(KColors.overlay(0)),
      enabledBorder: line(KColors.overlay(0)),
      focusedBorder: line(KColors.overlay(.34)),
      suffixIconConstraints: const BoxConstraints(minHeight: 48, minWidth: 51),
      suffixIcon: Padding(
        padding: const EdgeInsetsDirectional.only(end: 3),
        child: ValueListenableBuilder(
          valueListenable: _text,
          builder: (context, value, _) => _Send(
            label: l.twitchChatSend,
            ready: value.text.trim().isNotEmpty,
            onPressed: blocked ? null : _send,
          ),
        ),
      ),
    );
  }

  Widget _suggestionList(ChatStyle style) => Padding(
    padding: style.padding,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: style.fontSize * 2.8 * 5),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(style.fontSize),
        child: ColoredBox(
          color: KColors.bgElevated2,
          child: ListView.builder(
            key: const ValueKey('twitch-chat-suggestions'),
            shrinkWrap: true,
            padding: const EdgeInsets.all(4),
            itemCount: _suggestions.length,
            itemBuilder: (context, i) {
              final s = _suggestions[i];
              final emote = s.emote;
              final img = emote == null ? null : _c.image(emote.key);
              return Semantics(
                selected: i == _selected,
                child: KFocusable(
                  onActivate: () => _accept(s),
                  light: false,
                  shadow: false,
                  focusScale: 1,
                  radius: style.fontSize * .75,
                  semanticLabel: s.label,
                  builder: (context, active) => Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: style.fontSize * .7,
                      vertical: style.fontSize * .35,
                    ),
                    decoration: BoxDecoration(
                      color: KColors.overlay(
                        i == _selected || active ? .14 : 0,
                      ),
                      borderRadius: BorderRadius.circular(style.fontSize * .75),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: style.emoteHeight * 1.2,
                          height: style.emoteHeight,
                          child: img == null
                              ? Icon(
                                  emote == null
                                      ? Icons.alternate_email_rounded
                                      : Icons.emoji_emotions_outlined,
                                  size: style.fontSize * 1.3,
                                  color: style.secondary,
                                )
                              : Image(
                                  image: ResizeImage(
                                    FileImage(File(img.path)),
                                    height:
                                        (style.emoteHeight *
                                                MediaQuery.devicePixelRatioOf(
                                                  context,
                                                ))
                                            .round(),
                                    policy: ResizeImagePolicy.fit,
                                  ),
                                ),
                        ),
                        SizedBox(width: style.fontSize * .6),
                        Expanded(
                          child: ExcludeSemantics(
                            child: Text(
                              s.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: style.body,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// «Send» at the end of the field: a white disc once there is something to
/// send, a quiet sign before.
class _Send extends StatelessWidget {
  const _Send({
    required this.label,
    required this.ready,
    required this.onPressed,
  });

  final String label;
  final bool ready;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final lit = ready && onPressed != null;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        enabled: onPressed != null,
        child: KFocusable(
          key: const ValueKey('twitch-chat-send'),
          onActivate: onPressed,
          radius: 999,
          light: false,
          semanticLabel: label,
          builder: (context, active) => SizedBox.square(
            dimension: 44,
            child: Center(
              child: AnimatedContainer(
                duration: PaMotion.of(context).duration(KMotion.focus),
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: lit ? KColors.focusFill : KColors.overlay(0),
                ),
                child: Icon(
                  Icons.arrow_upward_rounded,
                  size: 20,
                  color: lit
                      ? KColors.focusLabel
                      : KColors.textPrimary.withValues(
                          alpha: onPressed == null ? .35 : .72,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Room modes as short texts, in a fixed order.
List<String> _modeTexts(AppLocalizations l, ChatRoomModes m) => [
  if (m.slowSeconds > 0) l.twitchChatModeSlow(m.slowSeconds),
  if (m.subscribersOnly) l.twitchChatModeSubsOnly,
  if (m.emoteOnly) l.twitchChatModeEmoteOnly,
  if (m.followersOnlyMinutes case final min?)
    min > 0 ? l.twitchChatModeFollowersFor(min) : l.twitchChatModeFollowersOnly,
  if (m.uniqueChat) l.twitchChatModeUnique,
];

/// Twitch's reason for a dropped message in the user's language.
String chatDropText(AppLocalizations l, String code, String message) =>
    switch (code) {
      'msg_slowmode' => l.twitchChatDropSlow,
      'msg_subsonly' => l.twitchChatDropSubsOnly,
      'msg_emoteonly' => l.twitchChatDropEmoteOnly,
      'msg_duplicate' || 'msg_r9k' => l.twitchChatDropDuplicate,
      _ when code.startsWith('msg_followersonly') =>
        l.twitchChatDropFollowersOnly,
      _ => l.twitchChatDropOther(message.isEmpty ? code : message),
    };
