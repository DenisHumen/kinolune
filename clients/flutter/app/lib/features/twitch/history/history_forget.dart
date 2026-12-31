// SPDX-License-Identifier: MPL-2.0
//
// Deleting from the history of the chat (TWI-053): the question says what
// goes and from where, the answer afterwards says what is already gone and
// what still waits for a connection.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_services.dart';
import '../../../twitch/history_pending.dart';
import '../../../twitch/twitch_history.dart';
import '../../../widgets/focusable.dart';
import '../../../widgets/k_overlays.dart';
import '../../../widgets/k_window.dart';
import '../../../widgets/settings_tiles.dart' show settingsLeadStyle;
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
      builder: (context, from) => KWindow(
        key: const ValueKey('twitch-history-forget-dialog'),
        title: all
            ? l.twitchHistoryDeleteAllAsk
            : l.twitchHistoryDeleteTalkAsk(name),
        // «(no messages)» in a sentence reads as a mistake.
        message: all && lines == 0
            ? l.twitchHistoryDeleteAllNone
            : all
            ? l.twitchHistoryDeleteAllWhat(count)
            : l.twitchHistoryDeleteTalkWhat(count),
        actions: [
          KButton(
            key: const ValueKey('twitch-history-forget-cancel'),
            label: l.commonCancel,
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          KButton(
            key: const ValueKey('twitch-history-forget-confirm'),
            label: l.twitchHistoryDelete,
            destructive: true,
            onPressed: from.hasData
                ? () => Navigator.of(context).pop(true)
                : null,
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Text(from.data ?? '…', style: settingsLeadStyle(context)),
            Text(l.twitchHistoryDeleteFinal, style: settingsLeadStyle(context)),
          ],
        ),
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
    // The profile may be another one by now.
    await history.forget(what.scope, id: what.id, profile: what.profile);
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

var _signingOut = false;

/// Signs out of Twitch with [signOut], which revokes the access: the
/// conversations of the account go with it from every profile, said before
/// and with «Undo» after (TWI-053). A sign-in that ran out does not come
/// here and deletes nothing.
///
/// Without a conversation it asks nothing, unless there is a [body]: what
/// signing out does besides.
Future<void> signOutAndForget(
  BuildContext context, {
  required String? account,
  required Future<void> Function() signOut,
  required String title,
  required String action,
  required Key confirmKey,
  String? body,
}) async {
  if (_signingOut) return;
  _signingOut = true;
  try {
    final l = context.l10n;
    final services = Services.read(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Also where the active profile hides the streams: they share the
    // sign-in.
    final history = account == null ? null : services.twitchHistory;
    var kept = false;
    var from = l.twitchHistoryDeleteWhereSynced;
    if (history != null) {
      try {
        kept = await history.accountLines(account!) > 0;
        if (kept) from = deletedFrom(l, await history.status());
      } catch (e) {
        // There may be some: they go, and it is said.
        debugPrint('Chat history: $e');
        kept = true;
      }
    }
    if (!context.mounted) return;
    if (kept || body != null) {
      final ok = await showKDialog<bool>(
        context: context,
        builder: (c) => KWindow(
          key: const ValueKey('twitch-sign-out-dialog'),
          title: title,
          message: [
            ?body,
            if (kept) ...[l.twitchHistorySignOutWarning, from],
          ].join('\n\n'),
          actions: [
            KButton(
              label: l.commonCancel,
              autofocus: true,
              onPressed: () => Navigator.pop(c, false),
            ),
            KButton(
              key: confirmKey,
              label: action,
              destructive: true,
              onPressed: () => Navigator.pop(c, true),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await signOut();
    if (!kept) return;
    // Not waited for: another account may sign in and out meanwhile.
    unawaited(
      forgetUnlessUndone(
        services,
        history!,
        messenger,
        l,
        PendingForget(CoreForgetScope.account, account!),
        message: l.twitchHistorySignOutDeleted,
      ),
    );
  } finally {
    _signingOut = false;
  }
}

/// «Sign out» of the account of this device.
Future<void> signOutOfTwitch(BuildContext context) {
  final l = context.l10n;
  final twitch = Services.read(context).twitch;
  return signOutAndForget(
    context,
    account: twitch.account?.userId,
    signOut: () async {
      try {
        await twitch.signOut();
      } catch (e) {
        // Twitch may not hear of it now; signed out here all the same.
        debugPrint('Twitch sign-out: $e');
        if (twitch.account != null) rethrow;
      }
    },
    title: l.twitchSignOutTitle,
    action: l.twitchSignOut,
    confirmKey: const ValueKey('twitch-sign-out-confirm'),
  );
}

/// Why a copy of the conversations stays where the app cannot delete it
/// now; null: it can.
String? staysThere(AppLocalizations l, CoreHistoryStatus s) {
  // A place that never had them has nothing to keep. With their sync
  // switched off it is only the file this device wrote before.
  bool there(CoreHistorySync p) =>
      p.holds || (s.sync_ == true && p.lastMs != null);
  final (cloud, folder) = (s.cloud, s.folder);
  if (there(cloud) && !cloud.enabled) return l.twitchHistoryStaysCloudOff;
  if (there(cloud) && cloud.readOnly) return l.twitchHistoryStaysCloudReadOnly;
  if (there(folder) && (!folder.enabled || folder.readOnly)) {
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
bool stillDeleting(CoreHistorySync s) =>
    s.deleting && (s.holds || s.lastMs != null);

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
