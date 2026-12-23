// SPDX-License-Identifier: MPL-2.0
//
// BUG-072: «Найдено ваше устройство „…“ — объединить?» as a system
// notification, next to the Home banner (HomeFamilyBanner). While the app
// runs (in front or in the background) it looks at the LAN now and then;
// another Kinolune device that is not joined yet gets one notification,
// and one more only if it later turns out to have the same media source.
// «Не сейчас» on the banner (Preferences.familyOfferSnoozedUntil) keeps
// the notifications quiet for the same week. A tap opens Home, where the
// banner joins in two steps (SYNC-015).
//
// With the app closed the agent on Linux and the LAN check on Android do the
// same (pa-server-notice, ServerNoticeWorker); `server-notices.json` keeps
// them and the app from telling twice ([familySeenKey]).
//
// The same source: this device hands the addresses of its sources to the
// core ([DeviceSync.setSourceMarks]); only short hashed marks of network
// sources go on the LAN, never the addresses, paths or passwords.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../services/preferences.dart';
import '../sources/server_notice.dart';
import '../sources/source_manager.dart';
import 'device_sync.dart';

/// The link a tap on the notice opens: Home with the join offer.
const kFamilyNoticeLink = 'kinolune://family/join';

/// True for [kFamilyNoticeLink] (with or without a button parameter).
bool isFamilyNoticeLink(String payload) {
  final u = Uri.tryParse(payload);
  return u != null &&
      u.scheme == 'kinolune' && // l10n-ignore
      u.host == 'family' &&
      u.path == '/join';
}

/// Android channel of the notice.
const kFamilyNoticeChannelId = 'family_devices';

/// The notification id: one at a time, a newer one replaces it.
const kFamilyNoticeId = 0x0F4A1172;

/// The key of family [id] among the shown notices of [ServerNoticeSeen].
String familySeenKey(String id) => 'fam-$id';

/// How many notified devices are remembered.
const _keep = 64;

/// One notice: the device found and whether it has the same source.
@immutable
class FamilyNotice {
  const FamilyNotice({required this.device, required this.sameSource});

  /// The name of the device found.
  final String device;

  /// It has one of this device's network sources too.
  final bool sameSource;
}

/// The addresses of the network sources in [manager] (no credentials:
/// [ManagedSource.address] never carries them); local folders are left out.
Future<List<String>> networkSourceAddresses(SourceManager manager) async {
  try {
    return [
      for (final s in await manager.list())
        if (s.type != SourceType.local) s.address,
    ];
  } catch (_) {
    return const [];
  }
}

/// Hands the addresses of this device's sources to the core (marks only go
/// on the LAN; a device of a family only answers lone devices that have the
/// same source). Errors are swallowed: the hint is a nicety.
Future<void> shareSourceMarks(
  DeviceSync sync,
  Future<List<String>> Function() addresses,
) async {
  if (!sync.available) return;
  try {
    await sync.setSourceMarks(await addresses());
  } catch (e) {
    debugPrint('Family notice: source marks not shared: $e');
  }
}

/// Looks for not-yet-joined devices of the user on the LAN and notifies
/// once per device (BUG-072).
class FamilyNotices {
  FamilyNotices({
    required this.sync,
    required this.preferences,
    required this.sourceAddresses,
    required this.show,
    this.inFront = _never,
    this.shown,
    DateTime Function()? clock,
    this.interval = const Duration(minutes: 1),
    this.firstDelay = const Duration(seconds: 20),
  }) : _clock = clock ?? DateTime.now;

  final DeviceSync sync;
  final Preferences preferences;

  /// The addresses of this device's sources (without credentials).
  final Future<List<String>> Function() sourceAddresses;

  /// Shows the notification; false when it could not.
  final Future<bool> Function(FamilyNotice notice) show;

  /// Whether the app is what the user looks at: the card on Home says it
  /// there, and a notification would ask for the permission in the middle of
  /// the first run (BUG-155).
  final bool Function() inFront;

  /// What was told about while the app was closed.
  final ServerNoticeSeen? shown;

  static bool _never() => false;

  final DateTime Function() _clock;

  /// How often it looks while the app runs.
  final Duration interval;

  /// The first look after [start]: the LAN needs a moment.
  final Duration firstDelay;

  Timer? _timer;
  bool _busy = false;

  /// Starts looking now and then; nothing where sync cannot run.
  void start() {
    if (!sync.available || _timer != null) return;
    _timer = Timer(firstDelay, () {
      unawaited(check());
      _timer = Timer.periodic(interval, (_) => unawaited(check()));
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<List<String>> _seen() async {
    try {
      final v = jsonDecode(
        await preferences.read(Preferences.familyNoticeSeen) ?? '[]',
      );
      return v is List ? [for (final e in v) '$e'] : [];
    } catch (_) {
      return [];
    }
  }

  Future<bool> _snoozed() async {
    final until = int.tryParse(
      await preferences.read(Preferences.familyOfferSnoozedUntil) ?? '',
    );
    return until != null && until > _clock().millisecondsSinceEpoch;
  }

  /// One look: at most one notification. Returns whether one was shown.
  Future<bool> check() async {
    if (_busy || !sync.available) return false;
    _busy = true;
    try {
      await shareSourceMarks(sync, sourceAddresses);
      if (sync.paired) return false;
      if (inFront() || await _snoozed()) return false;
      List<NearbyFamily> families;
      try {
        families = await sync.familiesNearby();
      } catch (_) {
        families = const [];
      }
      final seen = await _seen();
      final fresh = <String>[];
      FamilyNotice? notice;
      final told = <String>{};
      for (final f in families) {
        final toldBefore =
            await shown?.isSeen(familySeenKey(f.familyId)) ?? false;
        for (final name in f.devices) {
          final key = '${f.familyId}/$name';
          final keys = [key, if (f.sharedSources > 0) '$key/src'];
          final unseen = keys
              .where((k) => !seen.contains(k) && !(toldBefore && k == key))
              .toList();
          if (unseen.isEmpty) continue;
          fresh.addAll(unseen);
          told.add(f.familyId);
          notice ??= FamilyNotice(
            device: name,
            sameSource: f.sharedSources > 0,
          );
        }
      }
      if (notice == null || !await show(notice)) return false;
      final next = [...seen, ...fresh];
      await preferences.write(
        Preferences.familyNoticeSeen,
        jsonEncode(next.sublist(next.length > _keep ? next.length - _keep : 0)),
      );
      for (final id in told) {
        await shown?.mark(familySeenKey(id));
      }
      return true;
    } finally {
      _busy = false;
    }
  }
}
