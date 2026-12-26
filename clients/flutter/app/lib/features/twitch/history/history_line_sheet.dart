// SPDX-License-Identifier: MPL-2.0
//
// What can be done with a line of the history (TWI-053): play the
// recording from this moment, read the whole conversation, delete the
// message. A sheet from below, a dialog on TV.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import '../../../l10n/l10n.dart';
import '../../../screens/twitch/twitch_archive_library_view.dart'
    show playArchiveFile;
import '../../../screens/twitch/twitch_play.dart' show playTwitch;
import '../../../screens/twitch/twitch_widgets.dart' show showOpenOnTwitch;
import '../../../services/app_services.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/chat_moment.dart';
import '../../../twitch/history_pending.dart';
import '../../../twitch/twitch_history.dart';
import '../../../twitch/twitch_service.dart';
import '../../../widgets/k_overlays.dart';
import '../../../widgets/thing_row.dart';
import 'history_forget.dart';
import 'history_talk.dart';
import 'history_widgets.dart';

/// Shows the actions of [line]. [inTalk]: the page is the conversation
/// already. [leavePlayer]: the page lies over a player, which closes
/// before the recording opens. [onHide]: a deleted line leaves the list at
/// once and comes back with «Undo».
Future<void> showHistoryLineSheet(
  BuildContext context, {
  required CoreHistoryLine line,
  required TwitchHistory history,
  bool inTalk = false,
  bool leavePlayer = false,
  void Function(String id, {required bool hidden})? onHide,
}) async {
  final services = Services.read(context);
  final l = context.l10n;
  Future<ChatMoment> find() => findChatMoment(
    line,
    archive: services.visibleArchive,
    backend: services.twitch.backend,
  );
  final other = historyOther(line);
  final picked = await showKSheet<Object>(
    context: context,
    isScrollControlled: true,
    builder: (context) => _LineSheet(
      line: line,
      history: history,
      find: find,
      other: inTalk ? null : other,
    ),
  );
  if (!context.mounted) return;
  switch (picked) {
    case final ChatMoment m:
      await openChatMoment(context, line, m, leavePlayer: leavePlayer);
    case _Do.talk when other != null:
      await openTwitchTalk(context, other, leavePlayer: leavePlayer);
    case _Do.delete:
      onHide?.call(line.id, hidden: true);
      final messenger = ScaffoldMessenger.maybeOf(context);
      final profile = (await services.profiles?.activeProfile())?.syncId;
      final gone = await forgetUnlessUndone(
        services,
        history,
        messenger,
        l,
        PendingForget(CoreForgetScope.message, line.id, profile: profile ?? ''),
        message: l.twitchHistoryMessageDeleted,
      );
      if (!gone) onHide?.call(line.id, hidden: false);
    default:
  }
}

/// The other side of [line]: its author, or whom the user answered; null
/// for an own line to nobody.
TalkWith? historyOther(CoreHistoryLine line) => !line.own
    ? (userId: line.userId, login: line.login, name: historyName(line))
    : switch (line.replyLogin) {
        final login? => (
          userId: '',
          login: login,
          name: line.replyName ?? login,
        ),
        null => null,
      };

/// Plays the recording at [moment] of [line].
Future<void> openChatMoment(
  BuildContext context,
  CoreHistoryLine line,
  ChatMoment moment, {
  bool leavePlayer = false,
}) async {
  var at = context;
  if (leavePlayer) {
    // Two players would sound at once: back to the section first.
    final nav = Navigator.of(context, rootNavigator: true);
    nav.popUntil((r) => r.isFirst);
    at = nav.context;
  }
  switch (moment) {
    case MomentInFile(:final file, at: final from):
      await playArchiveFile(at, file, startAt: from);
    case MomentInVod(:final videoId, at: final from, :final video):
      final target = TwitchPlayTarget.vod(
        videoId,
        login: line.channel,
        title: video?.title,
        chapters: video?.chapters ?? const [],
        startAt: from,
        exact: true,
      );
      final twitch = Services.read(at).twitch;
      if (video != null &&
          video.subOnly &&
          twitch.routeFor(subOnly: true) == TwitchPlayRoute.openOnTwitch) {
        return showOpenOnTwitch(
          at,
          video.url,
          message: at.l10n.twitchSubOnlyMessage,
        );
      }
      await playTwitch(at, target);
    case MomentGone() || MomentUnknown():
  }
}

enum _Do { talk, delete }

class _LineSheet extends StatefulWidget {
  const _LineSheet({
    required this.line,
    required this.history,
    required this.find,
    required this.other,
  });

  final CoreHistoryLine line;
  final TwitchHistory history;
  final Future<ChatMoment> Function() find;
  final TalkWith? other;

  @override
  State<_LineSheet> createState() => _LineSheetState();
}

class _LineSheetState extends State<_LineSheet> {
  late var _moment = widget.find();

  @override
  Widget build(BuildContext context) {
    final _LineSheet(:line, :history, :other) = widget;
    final l = context.l10n;
    final d = KDensity.of(context);
    final nav = Navigator.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        key: const ValueKey('twitch-history-line-sheet'),
        padding: EdgeInsets.symmetric(vertical: d.gap / 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: HistoryLineView(line: line, history: history),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: HistoryDayHeader(
                channel: line.channel,
                day: historyDay(line.tsMs),
              ),
            ),
            FutureBuilder<ChatMoment>(
              future: _moment,
              builder: (context, snap) {
                final m = snap.connectionState == ConnectionState.done
                    ? snap.data
                    : null;
                final open = m is MomentInFile || m is MomentInVod;
                final title = switch (m) {
                  null => l.twitchHistoryMomentSearching,
                  MomentInFile() || MomentInVod() => l.twitchHistoryMomentOpen,
                  MomentGone() => l.twitchHistoryMomentGone,
                  MomentUnknown() => l.twitchHistoryMomentUnknown,
                };
                final tile = ThingRow(
                  key: const ValueKey('twitch-history-open-moment'),
                  autofocus: true,
                  picture: Icon(
                    open || m == null
                        ? Icons.play_circle_outline_rounded
                        : Icons.videocam_off_outlined,
                  ),
                  title: title,
                  detail: switch (m) {
                    MomentInFile(:final at) => l.twitchHistoryMomentFile(
                      _clock(at),
                    ),
                    MomentInVod(:final at) => l.twitchHistoryMomentVod(
                      _clock(at),
                    ),
                    MomentUnknown() => l.errorFixRetry,
                    _ => null,
                  },
                  // Stays in the way of the focus: a remote must not lose
                  // its place when the answer comes.
                  onTap: open
                      ? () => nav.pop<Object>(m)
                      : m is MomentUnknown
                      ? () => setState(() {
                          _moment = widget.find();
                        })
                      : () {},
                );
                // Nothing to press: a screen reader says so.
                return open || m is MomentUnknown
                    ? tile
                    : Semantics(
                        container: true,
                        enabled: false,
                        label: title,
                        child: ExcludeSemantics(child: tile),
                      );
              },
            ),
            if (other case final o?)
              ThingRow(
                key: const ValueKey('twitch-history-open-talk'),
                picture: const Icon(Icons.forum_outlined),
                title: l.twitchHistoryWith(o.name),
                onTap: () => nav.pop<Object>(_Do.talk),
              ),
            ThingRow(
              key: const ValueKey('twitch-history-delete-message'),
              picture: const Icon(Icons.delete_outline_rounded),
              title: l.twitchHistoryDeleteMessage,
              onTap: () => nav.pop<Object>(_Do.delete),
            ),
          ],
        ),
      ),
    );
  }
}

/// `1:02:07`.
String _clock(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
}
