// SPDX-License-Identifier: MPL-2.0
//
// Deleting from the history of the chat (TWI-053): the question says what
// goes and from where, the answer afterwards says what is already gone and
// what still waits for a connection.

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_services.dart';
import '../../../twitch/history_pending.dart';
import '../../../twitch/twitch_history.dart';
import '../../../widgets/k_overlays.dart';
import '../../../widgets/undo_snack.dart';

/// Asks and deletes [scope]: everything, or the conversation with [name].
/// Returns whether it was deleted here.
Future<bool> confirmForget(
  BuildContext context,
  TwitchHistory history,
  CoreForgetScope scope, {
  String id = '',
  String login = '',
  String name = '',
  required int lines,
}) async {
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final all = scope == CoreForgetScope.all;
  final count = l.twitchHistoryLines(lines);
  // The question is there at once; where it is deleted from follows, and
  // only then it can be answered with «Delete».
  final where = history.status().then((s) => deletedFrom(l, s)).catchError((
    Object e,
  ) {
    debugPrint('Chat history: $e');
    return l.twitchHistoryDeleteWhereSynced;
  });
  final ok = await showKDialog<bool>(
    context: context,
    builder: (context) => FutureBuilder<String>(
      future: where,
      builder: (context, from) => AlertDialog(
        key: const ValueKey('twitch-history-forget-dialog'),
        title: Text(
          all
              ? l.twitchHistoryDeleteAllAsk
              : l.twitchHistoryDeleteTalkAsk(name),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                all
                    ? l.twitchHistoryDeleteAllWhat(count)
                    : l.twitchHistoryDeleteTalkWhat(count),
              ),
              const SizedBox(height: 12),
              Text(from.data ?? '…'),
              const SizedBox(height: 12),
              Text(l.twitchHistoryDeleteFinal),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('twitch-history-forget-cancel'),
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('twitch-history-forget-confirm'),
            onPressed: from.hasData
                ? () => Navigator.of(context).pop(true)
                : null,
            child: Text(l.twitchHistoryDelete),
          ),
        ],
      ),
    ),
  );
  if (ok != true) return false;
  try {
    await history.forget(scope, id: id, login: login);
  } catch (e) {
    debugPrint('Chat history not deleted: $e');
    messenger?.showSnackBar(
      SnackBar(content: Text(l.twitchHistoryDeleteFailed)),
    );
    return false;
  }
  var said = l.twitchHistoryDeletedHere;
  try {
    said = deletedText(l, await history.status());
  } catch (e) {
    debugPrint('Chat history: $e');
  }
  messenger?.showSnackBar(SnackBar(content: Text(said)));
  return true;
}

/// Deletes [what] unless the user takes it back within a few seconds; also
/// when the app is closed in them. Returns whether it is gone; false: taken
/// back, or it failed, which was said.
Future<bool> forgetUnlessUndone(
  AppServices services,
  TwitchHistory history,
  ScaffoldMessengerState? messenger,
  AppLocalizations l,
  PendingForget what, {
  required String message,
}) async {
  final pending = PendingForgets(services.preferences);
  await pending.add(what);
  final undone = await showUndoSnack(
    messenger,
    message: message,
    undoLabel: l.commonUndo,
  );
  if (undone) {
    await pending.remove(what);
    return false;
  }
  try {
    await history.forget(what.scope, id: what.id);
    await pending.remove(what);
    return true;
  } catch (e) {
    // It stays written down: the next start tries again.
    debugPrint('Chat history not deleted: $e');
    messenger?.showSnackBar(
      SnackBar(content: Text(l.twitchHistoryDeleteFailed)),
    );
    return false;
  }
}

/// Why a copy of the conversations stays where the app cannot delete it
/// now; null: it can.
String? staysThere(AppLocalizations l, CoreHistoryStatus s) {
  // A place that never had them has nothing to keep.
  final (cloud, folder) = (s.cloud, s.folder);
  if (s.sync_ != true) return null;
  if (cloud.lastMs != null && !cloud.enabled) {
    return l.twitchHistoryStaysCloudOff;
  }
  if (cloud.lastMs != null && cloud.readOnly) {
    return l.twitchHistoryStaysCloudReadOnly;
  }
  if (folder.lastMs != null && (!folder.enabled || folder.readOnly)) {
    return l.twitchHistoryStaysFolder;
  }
  return null;
}

/// Where a deletion takes it from, said before.
String deletedFrom(AppLocalizations l, CoreHistoryStatus s) => [
  s.sync_ == true
      ? l.twitchHistoryDeleteWhereSynced
      : l.twitchHistoryDeleteWhereHere,
  ?staysThere(l, s),
].join('\n\n');

/// Files of [s] still hold what was deleted.
bool stillDeleting(CoreHistorySync s) => s.deleting && s.lastMs != null;

/// What is true right after a deletion.
String deletedText(AppLocalizations l, CoreHistoryStatus s) {
  final deleting = stillDeleting(s.cloud) || stillDeleting(s.folder);
  if (deleting) {
    if (staysThere(l, s) case final stays?) {
      return '${l.twitchHistoryDeletedHere}. $stays';
    }
  }
  return stillDeleting(s.cloud)
      ? l.twitchHistoryDeletedCloudLater
      : stillDeleting(s.folder)
      ? l.twitchHistoryDeletedFolderLater
      : l.twitchHistoryDeletedHere;
}
