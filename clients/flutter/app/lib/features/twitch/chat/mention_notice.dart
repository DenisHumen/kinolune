// SPDX-License-Identifier: MPL-2.0
//
// TWI-052: somebody answered or named the user while the chat is hidden —
// a short note over the video of a phone or TV. A new one replaces it.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass;

import '../../../l10n/l10n.dart';
import '../../../theme/kinolune_theme.dart';
import 'chat_model.dart';

/// How long the note stays.
const kMentionNoticeTime = Duration(seconds: 5);

/// Shows the line [line] holds for [kMentionNoticeTime].
class ChatMentionNotice extends StatefulWidget {
  const ChatMentionNotice({
    super.key,
    required this.line,
    required this.ownLogin,
    this.onTap,
  });

  final ValueNotifier<ChatLine?> line;
  final String? ownLogin;

  /// Opens the chat.
  final VoidCallback? onTap;

  @override
  State<ChatMentionNotice> createState() => _ChatMentionNoticeState();
}

class _ChatMentionNoticeState extends State<ChatMentionNotice> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Lines from before the chat was hidden are not news.
    widget.line.addListener(_changed);
  }

  void _changed() {
    _timer?.cancel();
    if (widget.line.value != null) {
      _timer = Timer(kMentionNoticeTime, () => widget.line.value = null);
    }
    setState(() {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.line.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final line = widget.line.value;
    if (line == null) return const SizedBox.shrink();
    final l = context.l10n;
    final d = KDensity.of(context);
    final name = line.displayName.isEmpty ? line.login : line.displayName;
    return Semantics(
      liveRegion: true,
      button: widget.onTap != null,
      child: GestureDetector(
        onTap: widget.onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: d.isTv ? 640 : 320),
          child: PaGlass(
            key: const ValueKey('twitch-chat-mention-notice'),
            borderRadius: BorderRadius.circular(d.controlRadius + 6),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: d.isTv ? 18 : 16,
                vertical: d.isTv ? 12 : 10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    line.repliesTo(widget.ownLogin)
                        ? l.twitchChatNoticeReply(name)
                        : l.twitchChatNoticeMention(name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: d.type.caption,
                      fontWeight: FontWeight.w700,
                      color: KColors.onArt,
                    ),
                  ),
                  Text(
                    line.plainText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: d.type.body,
                      color: KColors.onArt,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
