// SPDX-License-Identifier: MPL-2.0
//
// Why the last operation of the update agent failed, in the person's
// language (BUG-380).

import '../l10n/l10n.dart';
import '../sources/server_admin.dart';

/// The text of [os]'s last failure; null when there is none. What the agent
/// says by a code is translated, the words of the system stay as they are.
String? osUpdateErrorText(AppLocalizations l, ServerOsUpdate? os) {
  final version = os?.errorVersion ?? '';
  return switch (os?.errorCode) {
    'version-replaced' => l.osUpdateReplaced(version),
    'version-withdrawn' => l.osUpdateWithdrawn(version),
    _ => os?.error == null ? null : l.serverOsLastError(os!.error!),
  };
}
