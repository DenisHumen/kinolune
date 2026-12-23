// SPDX-License-Identifier: MPL-2.0
//
// Deletions from the chat history that wait for «Undo» (TWI-053): written
// down before the snack bar appears, so that closing the app in these
// seconds does not save what the user was told is going. The next start
// carries them out.

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:pa_core/pa_core.dart' show CoreForgetScope;

import '../services/preferences.dart';
import 'twitch_history.dart';

/// One of them: a message of [profile] (its syncId), or all of an account,
/// which every profile has.
class PendingForget {
  const PendingForget(this.scope, this.id, {this.profile = ''});

  static PendingForget? _parse(Object? json) => switch (json) {
    {
      'scope': final String scope,
      'id': final String id,
      'profile': final String profile,
    } =>
      switch (CoreForgetScope.values.asNameMap()[scope]) {
        final s? => PendingForget(s, id, profile: profile),
        null => null,
      },
    _ => null,
  };

  final CoreForgetScope scope;
  final String id;
  final String profile;

  Map<String, String> _json() => {
    'scope': scope.name,
    'id': id,
    'profile': profile,
  };

  @override
  bool operator ==(Object other) =>
      other is PendingForget &&
      other.scope == scope &&
      other.id == id &&
      other.profile == profile;

  @override
  int get hashCode => Object.hash(scope, id, profile);
}

/// The list of them in the preferences.
class PendingForgets {
  const PendingForgets(this._preferences);
  final Preferences _preferences;

  Future<List<PendingForget>> read() async {
    final text = await _preferences.read(Preferences.twitchHistoryPending);
    if (text == null) return const [];
    try {
      return [
        for (final e in jsonDecode(text) as List) ?PendingForget._parse(e),
      ];
    } catch (e) {
      debugPrint('Chat history: pending deletions: $e');
      return const [];
    }
  }

  Future<void> _write(List<PendingForget> all) => _preferences.write(
    Preferences.twitchHistoryPending,
    all.isEmpty ? null : jsonEncode([for (final p in all) p._json()]),
  );

  Future<void> add(PendingForget p) async =>
      _write([...(await read()).where((e) => e != p), p]);

  Future<void> remove(PendingForget p) async =>
      _write([...(await read()).where((e) => e != p)]);

  /// Carries out what the last run of the app left, for the active
  /// [profile]. What fails stays for the next start.
  Future<void> finish(TwitchHistory history, String profile) async {
    for (final p in await read()) {
      if (p.scope != CoreForgetScope.account && p.profile != profile) continue;
      try {
        await history.forget(p.scope, id: p.id);
        await remove(p);
      } catch (e) {
        debugPrint('Chat history not deleted: $e');
      }
    }
  }
}
