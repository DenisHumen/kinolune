// SPDX-License-Identifier: MPL-2.0
//
// The viewer card (TWI-049, ideas of Chatterino's user popup, no assets):
// a tap on a line shows its author — avatar, name, badges, the lines this
// viewer wrote in this session with their time — and "Reply", "Mention"
// and "Hide for me". No moderation of other people's messages.

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../screens/twitch/twitch_widgets.dart' show TwitchAccountAvatar;
import '../../../theme/kinolune_theme.dart';
import 'chat_controller.dart';
import 'chat_model.dart';
import 'chat_view.dart';
import 'name_color.dart';
import '../../../widgets/focusable.dart';
import '../../../widgets/glass_pill.dart' show MatteSurface;
import '../../../widgets/k_overlays.dart';

/// What the viewer picked on the card.
enum ChatViewerAction { reply, mention, thread, history, hide }

/// Finds the avatar url of a Twitch user id; null when unknown.
typedef ChatAvatarLookup = Future<String?> Function(String userId);

/// Shows the card of [line]'s author; the picked action, or null.
Future<ChatViewerAction?> showChatViewerCard(
  BuildContext context, {
  required ChatController controller,
  required ChatLine line,
  required bool canSend,
  bool canHistory = false,
  ChatAvatarLookup? avatar,
}) => showKSheet<ChatViewerAction>(
  context: context,
  isScrollControlled: true,
  builder: (context) => ChatViewerCard(
    controller: controller,
    line: line,
    canSend: canSend,
    canHistory: canHistory,
    avatar: avatar,
  ),
);

class ChatViewerCard extends StatefulWidget {
  const ChatViewerCard({
    super.key,
    required this.controller,
    required this.line,
    required this.canSend,
    this.canHistory = false,
    this.avatar,
  });

  final ChatController controller;

  /// The line that was tapped: "Reply" answers it.
  final ChatLine line;

  /// "Reply" and "Mention" need the input.
  final bool canSend;

  /// «The whole conversation» is kept (TWI-053).
  final bool canHistory;
  final ChatAvatarLookup? avatar;

  @override
  State<ChatViewerCard> createState() => _ChatViewerCardState();
}

class _ChatViewerCardState extends State<ChatViewerCard> {
  Future<String?>? _avatar;

  @override
  void initState() {
    super.initState();
    final id = widget.line.userId;
    final lookup = widget.avatar;
    if (id.isNotEmpty && lookup != null) {
      _avatar = lookup(id).catchError((Object e) {
        debugPrint('Viewer card: no avatar: $e');
        return null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final style = ChatStyle.of(context);
    final line = widget.line;
    final name = line.displayName.isEmpty ? line.login : line.displayName;
    final color = NameColors(style.background).of(line.color, line.login);
    final lines = widget.controller.messagesOf(line.login);
    final small = style.body.copyWith(
      color: style.secondary,
      fontSize: style.fontSize * .85,
    );
    final badges = [
      for (final b in line.badges)
        b.title.isNotEmpty ? b.title : _badgeName(l, b.setId),
    ];
    final avatarSize = d.isTv ? 64.0 : 48.0;
    final header = Row(
      children: [
        FutureBuilder<String?>(
          future: _avatar,
          builder: (context, snap) => TwitchAccountAvatar(
            login: line.login,
            name: name,
            url: snap.data,
            size: avatarSize,
          ),
        ),
        SizedBox(width: d.gap / 2),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: d.type.headline,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              if (line.displayName.toLowerCase() != line.login.toLowerCase())
                Text('@${line.login}', style: small),
              Text(
                l.twitchChatUxViewerLines(lines.length),
                key: const ValueKey('twitch-viewer-count'),
                style: small,
              ),
            ],
          ),
        ),
      ],
    );
    KButton action(
      Key key,
      ChatViewerAction value,
      IconData icon,
      String label, {
      bool primary = false,
    }) => KButton(
      key: key,
      primary: primary,
      autofocus: primary,
      icon: icon,
      label: label,
      onPressed: () => Navigator.of(context).pop(value),
    );
    final actions = Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        if (widget.canSend) ...[
          action(
            const ValueKey('twitch-viewer-reply'),
            ChatViewerAction.reply,
            Icons.reply_rounded,
            l.twitchChatUxReply,
            primary: true,
          ),
          action(
            const ValueKey('twitch-viewer-mention'),
            ChatViewerAction.mention,
            Icons.alternate_email_rounded,
            l.twitchChatUxMention,
          ),
        ],
        if (widget.controller.threadOf(line).length > 1)
          action(
            const ValueKey('twitch-viewer-thread'),
            ChatViewerAction.thread,
            Icons.forum_outlined,
            l.twitchChatThreadOpen,
          ),
        if (widget.canHistory)
          action(
            const ValueKey('twitch-viewer-history'),
            ChatViewerAction.history,
            Icons.history_rounded,
            l.twitchHistoryWhole,
          ),
        action(
          const ValueKey('twitch-viewer-hide'),
          ChatViewerAction.hide,
          Icons.visibility_off_outlined,
          l.twitchChatUxHideForMe,
        ),
      ],
    );
    final height = MediaQuery.sizeOf(context).height;
    return SafeArea(
      child: ConstrainedBox(
        key: const ValueKey('twitch-viewer-card'),
        constraints: BoxConstraints(maxHeight: height * .8),
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, d.isTv ? 24 : 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              if (badges.isNotEmpty) ...[
                SizedBox(height: d.gap / 4),
                Wrap(
                  spacing: d.gap / 4,
                  runSpacing: d.gap / 4,
                  children: [
                    for (final b in badges)
                      MatteSurface(
                        borderRadius: BorderRadius.circular(999),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: Text(b, style: small),
                        ),
                      ),
                  ],
                ),
              ],
              SizedBox(height: d.gap / 2),
              if (lines.isNotEmpty)
                Text(
                  l.twitchChatUxViewerSession,
                  style: TextStyle(
                    color: KColors.textSecondary,
                    fontWeight: FontWeight.w600,
                    fontSize: d.type.caption,
                  ),
                ),
              Flexible(
                child: ListView(
                  key: const ValueKey('twitch-viewer-lines'),
                  shrinkWrap: true,
                  reverse: true,
                  children: [
                    for (final m in lines.reversed)
                      Padding(
                        padding: EdgeInsets.symmetric(
                          vertical: style.lineGap / 2,
                        ),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              if (chatTime(context, m.timeMs) case final t?)
                                TextSpan(text: '$t  ', style: small),
                              if (m.fate == ChatLineFate.shown)
                                TextSpan(text: m.plainText)
                              else
                                TextSpan(
                                  text: l.twitchChatMessageDeleted,
                                  style: small.copyWith(
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                            ],
                          ),
                          style: style.body,
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(height: d.gap / 2),
              actions,
            ],
          ),
        ),
      ),
    );
  }
}

/// A badge without a title (anonymous chat): its role in words.
String _badgeName(AppLocalizations l, String setId) => switch (setId) {
  'broadcaster' => l.twitchChatUxBadgeBroadcaster,
  'moderator' => l.twitchChatUxBadgeModerator,
  'vip' => l.twitchChatUxBadgeVip,
  'subscriber' || 'founder' => l.twitchChatUxBadgeSubscriber,
  _ => setId,
};
