// SPDX-License-Identifier: MPL-2.0
//
// SYNC-021: interface settings of a profile on all of its devices. A
// change of a whitelisted setting («Приглушать просмотренное», the
// language, «Скрывать спойлеры», …) is recorded in the core as a
// `setting.set` op of the active profile; the family's devices apply it
// without a restart (the settings are ValueNotifiers of AppServices). The
// last edit wins (HLC, in the core). Free and local: only the user's own
// devices, never our servers.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart' as core;

import '../services/preferences.dart';
import 'device_sync.dart';

/// Settings that sync between the devices of a profile: how the user sees
/// the app, not what belongs to one device (window, player engine,
/// folders, cache, downloads), no passwords or consents. The core keeps
/// the same list (`pa_sync::ui_settings::KEYS`) and refuses any other key.
const Set<String> uiSyncedSettingKeys = {
  Preferences.locale,
  Preferences.metadataLanguage,
  Preferences.hideSpoilers,
  Preferences.dimWatched,
  Preferences.watchedLast,
  Preferences.showTwitch,
  Preferences.twitchChatPauseAnimations,
  Preferences.continuousPlayback,
  Preferences.takeoverPause,
};

/// Where the family's values of the interface settings live.
abstract class UiSettingsReplica {
  /// Records a local change of [key] of [profile] (`profiles.sync_id`):
  /// [value] is the preference text, null the default. False while the
  /// device has no family.
  Future<bool> record(String profile, String key, String? value);

  /// The family's values of [profile]'s settings changed while sync was
  /// on: key → preference text (null: the default).
  Future<Map<String, String?>> read(String profile);

  /// Fires when another device's change may have arrived.
  Stream<void> get changes;
}

/// No family sync (tests, builds without the core).
class NoUiSettingsReplica implements UiSettingsReplica {
  const NoUiSettingsReplica();

  @override
  Future<bool> record(String profile, String key, String? value) async =>
      false;

  @override
  Future<Map<String, String?>> read(String profile) async => const {};

  @override
  Stream<void> get changes => const Stream.empty();
}

/// [UiSettingsReplica] on the Rust core: ops go with the family sync of
/// [_library]; [events] are the sync service's events.
class CoreUiSettingsReplica implements UiSettingsReplica {
  CoreUiSettingsReplica(this._library, Stream<SyncEvent> events)
    : changes = events
          .where(
            (e) =>
                e.kind == SyncEventKind.libraryChanged ||
                e.kind == SyncEventKind.paired,
          )
          .map((_) {});

  final core.CoreLibrary _library;

  @override
  final Stream<void> changes;

  @override
  Future<bool> record(String profile, String key, String? value) =>
      _library.recordUiSetting(profile: profile, key: key, value: value);

  @override
  Future<Map<String, String?>> read(String profile) async => {
    for (final s in await _library.uiSettings(profile: profile)) s.key: s.value,
  };
}

/// Devices in one process (widget tests, the demo): each [replica] is a
/// device; a change reaches the others at once. Stamps are a Lamport
/// counter with the device id as tie-break, like the core's HLC.
class MemoryUiSettingsHub {
  final List<MemoryUiSettingsReplica> _replicas = [];
  int _clock = 0;

  /// Whether changes travel (false: the devices are out of reach).
  bool connected = true;

  /// A new device of the family.
  MemoryUiSettingsReplica replica(String deviceId) {
    final r = MemoryUiSettingsReplica._(this, deviceId);
    _replicas.add(r);
    return r;
  }

  /// Delivers every device's changes to the others (after reconnecting).
  void exchange() {
    for (final from in _replicas) {
      for (final e in from._registers.entries) {
        for (final to in _replicas) {
          if (to != from) to._receive(e.key, e.value);
        }
      }
    }
  }
}

typedef _Stamp = (int, String);

/// One device of a [MemoryUiSettingsHub].
class MemoryUiSettingsReplica implements UiSettingsReplica {
  MemoryUiSettingsReplica._(this._hub, this.deviceId);

  final MemoryUiSettingsHub _hub;
  final String deviceId;
  final Map<(String, String), (String?, _Stamp)> _registers = {};
  final StreamController<void> _changes = StreamController.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<bool> record(String profile, String key, String? value) async {
    if (!uiSyncedSettingKeys.contains(key)) {
      throw ArgumentError.value(key, 'key', 'not an interface setting');
    }
    final reg = (value, (++_hub._clock, deviceId));
    _registers[(profile, key)] = reg;
    if (_hub.connected) {
      for (final r in _hub._replicas) {
        if (r != this) r._receive((profile, key), reg);
      }
    }
    return true;
  }

  void _receive((String, String) at, (String?, _Stamp) reg) {
    if (!uiSyncedSettingKeys.contains(at.$2)) return;
    final known = _registers[at];
    if (known != null && _newer(known.$2, reg.$2)) return;
    if (known != null && known.$2 == reg.$2) return;
    _registers[at] = reg;
    if (known?.$1 != reg.$1 || known == null) _changes.add(null);
  }

  static bool _newer(_Stamp a, _Stamp b) =>
      a.$1 > b.$1 || (a.$1 == b.$1 && a.$2.compareTo(b.$2) > 0);

  @override
  Future<Map<String, String?>> read(String profile) async => {
    for (final e in _registers.entries)
      if (e.key.$1 == profile) e.key.$2: e.value.$1,
  };

  @visibleForTesting
  void dispose() => _changes.close();
}
