// SPDX-License-Identifier: MPL-2.0
//
// Deleting from the history of the chat (TWI-053): the question says what
// goes and from where, the answer afterwards says what is already gone and
// what still waits for a connection.

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import '../../../l10n/l10n.dart';
import '../../../twitch/twitch_history.dart';
import '../../../widgets/k_overlays.dart';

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
  var synced = false;
  try {
    synced = (await history.status()).sync_ == true;
  } catch (e) {
    debugPrint('Chat history: $e');
  }
  if (!context.mounted) return false;
  final all = scope == CoreForgetScope.all;
  final count = l.twitchHistoryLines(lines);
  final ok = await showKDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('twitch-history-forget-dialog'),
      title: Text(
        all ? l.twitchHistoryDeleteAllAsk : l.twitchHistoryDeleteTalkAsk(name),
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
            Text(
              synced
                  ? l.twitchHistoryDeleteWhereSynced
                  : l.twitchHistoryDeleteWhereHere,
            ),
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
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.twitchHistoryDelete),
        ),
      ],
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

/// Files of [s] still hold what was deleted. A place that never had them
/// has nothing to delete.
bool stillDeleting(CoreHistorySync s) => s.deleting && s.lastMs != null;

/// What is true right after a deletion.
String deletedText(AppLocalizations l, CoreHistoryStatus s) =>
    stillDeleting(s.cloud)
    ? l.twitchHistoryDeletedCloudLater
    : stillDeleting(s.folder)
    ? l.twitchHistoryDeletedFolderLater
    : l.twitchHistoryDeletedHere;
