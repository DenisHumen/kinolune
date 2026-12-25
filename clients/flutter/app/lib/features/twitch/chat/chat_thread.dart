// SPDX-License-Identifier: MPL-2.0
//
// A thread of replies (TWI-052): the first message and everything that
// answers it, as far as the chat still keeps the lines; new replies join
// while it is open. A sheet from below, a dialog on TV: Esc or Back closes
// it, the arrows of a remote or keyboard scroll the list.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../widgets/focusable.dart';
import '../../../l10n/l10n.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../widgets/k_overlays.dart';
import 'chat_controller.dart';
import 'chat_model.dart';
import 'chat_view.dart';

/// Shows the thread of [line]; the line to answer when "Reply" was
/// pressed, else null.
Future<ChatLine?> showChatThread(
  BuildContext context, {
  required ChatController controller,
  required ChatLine line,
  required bool canSend,
  bool pauseAnimations = false,
  String? historyName,
  VoidCallback? onHistory,
}) => showKSheet<ChatLine>(
  context: context,
  isScrollControlled: true,
  builder: (context) => ChatThread(
    controller: controller,
    line: line,
    canSend: canSend,
    pauseAnimations: pauseAnimations,
    historyName: historyName,
    onHistory: onHistory,
  ),
);

class ChatThread extends StatefulWidget {
  const ChatThread({
    super.key,
    required this.controller,
    required this.line,
    required this.canSend,
    this.pauseAnimations = false,
    this.historyName,
    this.onHistory,
  });

  final ChatController controller;

  /// Any line of the thread.
  final ChatLine line;

  /// "Reply" needs the input.
  final bool canSend;
  final bool pauseAnimations;

  /// «The whole conversation with …» (TWI-053): called once the thread is
  /// closed; null hides the button.
  final VoidCallback? onHistory;
  final String? historyName;

  @override
  State<ChatThread> createState() => _ChatThreadState();
}

class _ChatThreadState extends State<ChatThread> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls by the arrows; at the end of the list the focus goes on to
  /// the buttons.
  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final p = _scroll.position;
    final step = p.viewportDimension / 2;
    final to = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => p.pixels + step,
      LogicalKeyboardKey.arrowUp => p.pixels - step,
      _ => null,
    }?.clamp(p.minScrollExtent, p.maxScrollExtent);
    if (to == null || (to - p.pixels).abs() < 1) return KeyEventResult.ignored;
    unawaited(
      _scroll.animateTo(
        to,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      ),
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final height = MediaQuery.sizeOf(context).height;
    return SafeArea(
      child: ConstrainedBox(
        key: const ValueKey('twitch-chat-thread'),
        constraints: BoxConstraints(maxHeight: height * .7),
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, d.isTv ? 24 : 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListenableBuilder(
                listenable: widget.controller,
                builder: (context, _) => Text(
                  l.twitchChatThreadTitle(
                    widget.controller
                        .threadOf(widget.line)
                        .where((m) => m.isReply)
                        .length,
                  ),
                  key: const ValueKey('twitch-chat-thread-title'),
                  style: TextStyle(
                    fontSize: d.type.headline,
                    fontWeight: FontWeight.w600,
                    color: KColors.textPrimary,
                  ),
                ),
              ),
              SizedBox(height: d.gap / 4),
              Flexible(
                child: Focus(
                  autofocus: true,
                  onKeyEvent: _key,
                  // The sheet is its ground.
                  child: ChatOnPage(
                    child: TwitchChatView(
                      controller: widget.controller,
                      thread: widget.line,
                      scrollController: _scroll,
                      pauseAnimations: widget.pauseAnimations,
                    ),
                  ),
                ),
              ),
              SizedBox(height: d.gap / 4),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.end,
                children: [
                  if (widget.onHistory case final open?)
                    KButton(
                      key: const ValueKey('twitch-chat-thread-history'),
                      onPressed: () {
                        Navigator.of(context).pop();
                        open();
                      },
                      icon: Icons.history_rounded,
                      label: l.twitchHistoryWith(widget.historyName ?? ''),
                    ),
                  KButton(
                    key: const ValueKey('twitch-chat-thread-close'),
                    onPressed: () => Navigator.of(context).pop(),
                    label: l.twitchClose,
                  ),
                  if (widget.canSend)
                    KButton(
                      key: const ValueKey('twitch-chat-thread-reply'),
                      primary: true,
                      onPressed: () => Navigator.of(context)
                          .pop(widget.controller.threadOf(widget.line).first),
                      icon: Icons.reply_rounded,
                      label: l.twitchChatUxReply,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
