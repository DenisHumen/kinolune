// SPDX-License-Identifier: MPL-2.0
//
// «Напомнить» on a scheduled broadcast (TWI-036). There is no cloud and no
// alarm at a fixed time: Twitch streams start late or early, and the app
// already watches channels for "X is live" (TWI-009, EventSub or polling,
// also in the background on Android). So a reminder turns that on for the
// channel: it becomes a Kinolune favourite with its bell on, and the
// notification comes when the broadcast really starts. The reminder
// remembers whether it switched the bell (or the favourite) on itself and
// switches it back off when cancelled; a reminder is forgotten 12 hours
// after the planned start. Stored per device in the preferences, like the
// bell itself.

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../services/preferences.dart';
import '../../../twitch/twitch_models.dart';
import '../../../twitch/twitch_service.dart';

/// Preferences key of the reminders (JSON list).
const twitchRemindersKey = 'twitch_schedule_reminders'; // l10n-ignore

/// How long after its planned start a reminder is kept.
const twitchReminderKeep = Duration(hours: 12);

@immutable
class TwitchReminder {
  const TwitchReminder({
    required this.login,
    required this.segmentId,
    required this.start,
    this.turnedBellOn = false,
    this.addedFavorite = false,
  });

  final String login;
  final String segmentId;
  final DateTime start;

  /// The reminder switched the channel's bell on (and turns it off again).
  final bool turnedBellOn;

  /// The reminder made the channel a favourite (and removes it again).
  final bool addedFavorite;

  Map<String, Object> toJson() => {
    'login': login,
    'segment': segmentId,
    'start': start.millisecondsSinceEpoch,
    'bell': turnedBellOn,
    'favorite': addedFavorite,
  };

  static TwitchReminder? fromJson(Object? json) {
    if (json is! Map) return null;
    final login = json['login'];
    final segment = json['segment'];
    final start = json['start'];
    if (login is! String || segment is! String || start is! int) return null;
    return TwitchReminder(
      login: login,
      segmentId: segment,
      start: DateTime.fromMillisecondsSinceEpoch(start),
      turnedBellOn: json['bell'] == true,
      addedFavorite: json['favorite'] == true,
    );
  }
}

/// What a press on «Напомнить» did.
enum TwitchReminderResult { set, cleared }

/// Reminders of scheduled broadcasts on this device.
class TwitchReminders extends ChangeNotifier {
  TwitchReminders({required this.preferences, required this.twitch});

  final Preferences preferences;
  final TwitchService twitch;

  List<TwitchReminder> _all = const [];
  bool _loaded = false;

  List<TwitchReminder> get all => _all;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final now = twitch.clock();
    final raw = await preferences.read(twitchRemindersKey);
    final list = <TwitchReminder>[];
    if (raw != null) {
      try {
        final json = jsonDecode(raw);
        if (json is List) {
          for (final j in json) {
            final r = TwitchReminder.fromJson(j);
            if (r != null && now.isBefore(r.start.add(twitchReminderKeep))) {
              list.add(r);
            }
          }
        }
      } on FormatException catch (e) {
        debugPrint('Twitch reminders unreadable: $e');
      }
    }
    _all = list;
    notifyListeners();
  }

  bool isSet(String login, String segmentId) =>
      _all.any((r) => r.login == login && r.segmentId == segmentId);

  /// Sets or clears the reminder of [segment] on [channel].
  Future<TwitchReminderResult> toggle(
    TwitchChannel channel,
    TwitchScheduleSegment segment,
  ) async {
    await load();
    final login = channel.login;
    final existing = _all
        .where((r) => r.login == login && r.segmentId == segment.id)
        .firstOrNull;
    if (existing != null) {
      _all = [
        for (final r in _all)
          if (r != existing) r,
      ];
      await _save();
      // Undo what this reminder switched on, unless another one needs it.
      final others = _all.any((r) => r.login == login);
      if (!others) {
        if (existing.addedFavorite) {
          await twitch.removeFavorite(login);
        } else if (existing.turnedBellOn) {
          await twitch.setNotify(login, false);
        }
      }
      notifyListeners();
      return TwitchReminderResult.cleared;
    }
    final addedFavorite = !twitch.isFavorite(login);
    if (addedFavorite) await twitch.addFavorite(channel);
    final turnedBellOn = !twitch.notifyOf(login);
    if (turnedBellOn) await twitch.setNotify(login, true);
    _all = [
      ..._all,
      TwitchReminder(
        login: login,
        segmentId: segment.id,
        start: segment.start,
        turnedBellOn: turnedBellOn,
        addedFavorite: addedFavorite,
      ),
    ];
    await _save();
    notifyListeners();
    return TwitchReminderResult.set;
  }

  Future<void> _save() => preferences.write(
    twitchRemindersKey,
    _all.isEmpty ? null : jsonEncode([for (final r in _all) r.toJson()]),
  );
}
