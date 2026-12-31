// SPDX-License-Identifier: MPL-2.0
//
// BUG-349: our relay (Kinolune+, SUB-011) is used up for the month. It is
// not a server that does not answer: the app says what happened and until
// when, wherever it would say «недоступен» (the settings of the server, the
// banner, the status screen, errors of a source). The usage, the limit and
// the date come only from the backend's answer.

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../l10n/l10n.dart';
import '../screens/detail_sections.dart' show formatSize;
import '../widgets/format.dart';

/// Why our relay serves nobody of this account for now.
enum RelayRefusalReason {
  /// The account used up its traffic of the month.
  limitReached('relay_limit_reached'), // l10n-ignore

  /// All subscribers together used up the relay's.
  full('relay_full'); // l10n-ignore

  const RelayRefusalReason(this.code);

  /// The code of the backend and the core.
  final String code;

  static RelayRefusalReason? parse(String? code) =>
      values.where((r) => r.code == code).firstOrNull;

  /// The reason an error text of the core names, if any.
  static RelayRefusalReason? inText(String? text) => text == null
      ? null
      : values.where((r) => text.contains(r.code)).firstOrNull;
}

/// What the backend answered.
@immutable
class RelayRefusal {
  const RelayRefusal(
    this.reason, {
    this.usedBytes,
    this.limitBytes,
    this.resetsAt,
  });

  final RelayRefusalReason reason;

  /// What the account used this month.
  final int? usedBytes;
  final int? limitBytes;

  /// When the relay works again.
  final DateTime? resetsAt;

  bool isOver(DateTime now) => !(resetsAt?.isAfter(now) ?? true);
}

/// The refusal in force, null while our relay works (or was not asked).
/// Set by `PlusRelayController`.
final relayRefusal = ValueNotifier<RelayRefusal?>(null);

/// What happened, until when, and what still works.
String relayRefusalText(AppLocalizations l, RelayRefusal r) {
  final locale = l.localeName;
  final at = r.resetsAt?.toLocal();
  final until = at == null
      ? null
      : '${DateFormat.MMMMd(locale).format(at)}, '
            '${clockTime(locale, at)}';
  final used = r.usedBytes;
  final limit = r.limitBytes;
  String size(int bytes) => formatSize(l, Locale(locale), bytes);
  return [
    switch (r.reason) {
      RelayRefusalReason.limitReached =>
        until == null
            ? l.serverRemoteRelayUsedUp
            : l.serverRemoteRelayUsedUpUntil(until),
      RelayRefusalReason.full =>
        until == null
            ? l.serverRemoteRelayFull
            : l.serverRemoteRelayFullUntil(until),
    },
    if (r.reason == RelayRefusalReason.limitReached &&
        used != null &&
        limit != null)
      l.serverRemoteRelayUsage(size(used), size(limit)),
    l.serverRemoteRelayRefusedStillWorks,
  ].join(' ');
}

/// The words for [reason] found in an error of the core: with the usage and
/// the date when the backend gave them.
String relayReasonText(AppLocalizations l, RelayRefusalReason reason) {
  final known = relayRefusal.value;
  return relayRefusalText(
    l,
    known != null && known.reason == reason ? known : RelayRefusal(reason),
  );
}
