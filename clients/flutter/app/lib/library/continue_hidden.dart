// SPDX-License-Identifier: MPL-2.0
//
// «Скрыть из «Продолжить просмотр»» (UI-063): a movie, or a show by any
// of its episodes, leaves the Continue and Up Next rows of Home until it is
// played again. Nothing in the library changes: the position and the
// watched marks stay, and the item comes back by itself as soon as its
// progress is newer than the moment it was hidden. Kept per profile on
// this device (preferences), not synced.

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../integration/library.dart';
import '../services/preferences.dart';

/// The items hidden from «Продолжить просмотр».
class ContinueHidden extends ChangeNotifier {
  ContinueHidden(this._preferences, {required this.profile});

  final Preferences _preferences;

  /// The active profile, whose marks are read and written.
  final String Function() profile;

  /// `<profile>/<key>` → the progress time (ms) the item was hidden at.
  final Map<String, int> _hidden = {};

  /// At most this many marks are kept; the oldest go first.
  static const limit = 200;

  /// The key an item hides under: a show for its episodes, so that the
  /// next episode of a hidden show stays hidden too.
  static String keyOf(LibraryItem item) =>
      item.kind == ItemKind.episode && item.showId != null
      ? item.showId!
      : item.id;

  String _slot(String key) => '${profile()}/$key';

  Future<void> load() async {
    final raw = await _preferences.read(Preferences.continueHidden);
    if (raw == null) return;
    try {
      final map = jsonDecode(raw) as Map<String, Object?>;
      _hidden
        ..clear()
        ..addAll({
          for (final e in map.entries)
            if (e.value case final int v) e.key: v,
        });
      notifyListeners();
    } catch (e) {
      debugPrint('Hidden Continue entries not read: $e');
    }
  }

  /// Whether [item], last played at [updatedAt], stays out of the rows.
  bool hides(LibraryItem item, DateTime updatedAt) {
    final at = _hidden[_slot(keyOf(item))];
    return at != null && updatedAt.millisecondsSinceEpoch <= at;
  }

  /// Hides [item] whose row shows progress of [updatedAt]. Returns the
  /// mark it had (for «Отменить»).
  Future<int?> hide(LibraryItem item, DateTime updatedAt) async {
    final slot = _slot(keyOf(item));
    final before = _hidden.remove(slot);
    final at = updatedAt.millisecondsSinceEpoch;
    _hidden[slot] = before == null || before < at ? at : before;
    while (_hidden.length > limit) {
      _hidden.remove(_hidden.keys.first);
    }
    notifyListeners();
    await _save();
    return before;
  }

  /// Puts back what [hide] replaced: the item shows again.
  Future<void> restore(LibraryItem item, int? before) async {
    final slot = _slot(keyOf(item));
    if (before == null) {
      _hidden.remove(slot);
    } else {
      _hidden[slot] = before;
    }
    notifyListeners();
    await _save();
  }

  Future<void> _save() => _preferences.write(
    Preferences.continueHidden,
    _hidden.isEmpty ? null : jsonEncode(_hidden),
  );
}
