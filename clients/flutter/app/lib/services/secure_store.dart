// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secrets of the app (the TMDB key) in the platform keystore: Android
/// Keystore-backed storage, libsecret on Linux. If the keystore is not
/// available (e.g. no Secret Service on a headless desktop) or does not
/// answer within [PlatformSecureStore.callTimeout] (a locked keyring waiting
/// for an unlock prompt nobody sees), values are kept in memory for the
/// session only. On iPhone and iPad ([KeychainSecureStore]) a call that
/// fails throws [SecureStoreException] instead: the keychain is there, it
/// only cannot answer now (BUG-254).
abstract class SecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);

  static const tmdbKey = 'tmdb_api_key';

  /// The user's own TheTVDB key and personal Fanart.tv key (META-012).
  static const tvdbKey = 'tvdb_api_key';
  static const tvdbPin = 'tvdb_pin';
  static const fanartKey = 'fanart_api_key';

  /// The user's AniDB account (META-011, desktop only).
  static const anidbUser = 'anidb_username';
  static const anidbPassword = 'anidb_password';

  /// The user's key for the LLM fallback of recognition (META-020).
  static const aiKey = 'ai_api_key';

  /// Where app versions before LIB-018 kept SMB passwords. Read once to move
  /// them into the core's secret store, then deleted
  /// (`AppServices.migrateLegacySmbPasswords`).
  static String smbPassword(String sourceId) => 'smb_password_$sourceId';
}

/// The keychain did not give or take a secret. The secret itself is as it
/// was. [code]: `locked` (the device is locked), `timeout`, `unavailable`
/// (a build without a keychain) or `failed`.
class SecureStoreException implements Exception {
  const SecureStoreException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() =>
      'SecureStoreException($code${message == null ? '' : ': $message'})';
}

/// The secure store of this platform.
SecureStore platformSecureStore() =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
    ? KeychainSecureStore()
    : PlatformSecureStore();

/// BUG-254: the Keychain of iPhone and iPad, over the app's runner
/// (`ios/Runner/KeychainSecrets.swift`).
///
/// iOS may start the app in the background while the device is locked, and
/// the screen later takes over the same process. So one failed call says
/// nothing about the next one: every call asks the Keychain, and a failure
/// goes to the caller. Whoever needs the secret reads it again when the app
/// comes to the front ([SecretLoads]).
class KeychainSecureStore implements SecureStore {
  KeychainSecureStore({
    MethodChannel? channel,
    this.callTimeout = PlatformSecureStore.callTimeout,
  }) : _channel = channel ?? const MethodChannel('app.kinolune/secure_store');

  final MethodChannel _channel;
  final Duration callTimeout;

  /// Only for `unavailable`: a simulator build without a signature has no
  /// Keychain at all, and its secrets live as long as the session.
  final _session = <String, String>{};

  @override
  Future<String?> read(String key) async {
    try {
      return await _call<String>('load', {'key': key});
    } on SecureStoreException catch (e) {
      if (e.code != 'unavailable') rethrow;
      return _session[key];
    }
  }

  @override
  Future<void> write(String key, String? value) async {
    try {
      if (value == null) {
        await _call<bool>('remove', {'key': key});
      } else {
        await _call<void>('save', {'key': key, 'value': value});
      }
    } on SecureStoreException catch (e) {
      if (e.code != 'unavailable') rethrow;
      if (value == null) {
        _session.remove(key);
      } else {
        _session[key] = value;
      }
    }
  }

  Future<T?> _call<T>(String method, Map<String, String> arguments) async {
    try {
      return await _channel
          .invokeMethod<T>(method, arguments)
          .timeout(callTimeout);
    } on TimeoutException {
      throw const SecureStoreException('timeout');
    } on PlatformException catch (e) {
      throw SecureStoreException(e.code, e.message);
    } on MissingPluginException catch (e) {
      // Asked before the runner attached the channel to a new engine: an
      // empty session here would read as "no secret".
      throw SecureStoreException('failed', e.message);
    }
  }
}

/// BUG-254: what the app loads from the [SecureStore] at its start. A load
/// the keychain refused waits here, and runs [again] when the app comes to
/// the front.
class SecretLoads {
  final _missed = <String, Future<void> Function()>{};
  int _fronts = 0;

  /// Whether the load [name] still waits for the keychain.
  bool isMissed(String name) => _missed.containsKey(name);

  /// The user has set [name] anew: nothing is left to read for it.
  void settle(String name) => _missed.remove(name);

  /// Runs [load]. A [SecureStoreException] keeps it for [again]; other
  /// errors go to the caller.
  Future<void> run(String name, Future<void> Function() load) async {
    while (true) {
      final fronts = _fronts;
      try {
        await load();
        _missed.remove(name);
        return;
      } on SecureStoreException catch (e) {
        debugPrint('Secrets for $name not read: $e');
        // The app came to the front while the keychain was refusing: that
        // [again] did not know this load yet.
        if (fronts != _fronts) continue;
        _missed[name] = load;
        return;
      }
    }
  }

  /// Runs the missed loads; whether there were any.
  Future<bool> again() async {
    _fronts++;
    final missed = Map.of(_missed);
    _missed.clear();
    for (final MapEntry(key: name, value: load) in missed.entries) {
      try {
        await run(name, load);
      } catch (e) {
        debugPrint('Secrets for $name not used: $e');
      }
    }
    return missed.isNotEmpty;
  }
}

/// Every platform except iPhone and iPad.
class PlatformSecureStore implements SecureStore {
  PlatformSecureStore();

  /// Longest wait for the keystore; libsecret can wait forever for an
  /// unlock prompt (CORE-007).
  static const callTimeout = Duration(seconds: 5);

  /// macOS (PKG-019): the login keychain. The data protection keychain needs
  /// a keychain-access-groups entitlement tied to a Team ID, which the
  /// ad-hoc signed GitHub build does not have.
  final _storage = const FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  final _memory = <String, String>{};
  bool _broken = false;
  Future<bool>? _probe;

  /// libsecret aborts the process (uncatchable C++ exception) when no Secret
  /// Service is running, so on Linux check D-Bus for one first.
  Future<bool> _available() => _probe ??= _probeSecretService();

  static Future<bool> _probeSecretService() async {
    if (kIsWeb || !Platform.isLinux) return true;
    for (final method in ['ListNames', 'ListActivatableNames']) {
      try {
        final r = await Process.run('dbus-send', [
          '--session',
          '--print-reply',
          '--dest=org.freedesktop.DBus',
          '/org/freedesktop/DBus',
          'org.freedesktop.DBus.$method',
        ]).timeout(const Duration(seconds: 2));
        if (r.exitCode == 0 &&
            '${r.stdout}'.contains('org.freedesktop.secrets')) {
          if (await _defaultKeyringLocked()) {
            debugPrint(
              'The default keyring is locked: secrets are kept for this '
              'session only.',
            );
            return false;
          }
          return true;
        }
      } catch (_) {
        // dbus-send missing or no session bus.
      }
    }
    debugPrint(
      'No Secret Service on D-Bus: secrets are kept for this session only.',
    );
    return false;
  }

  /// libsecret runs on the UI thread and waits for an unlock prompt when
  /// the keyring is locked; on a headless or HTPC session that prompt never
  /// comes and the app freezes (CORE-007). Reading `Locked` never prompts.
  /// A keyring that does not answer counts as locked.
  static Future<bool> _defaultKeyringLocked() async {
    try {
      final r = await Process.run('dbus-send', [
        '--session',
        '--print-reply',
        '--reply-timeout=2000',
        '--dest=org.freedesktop.secrets',
        '/org/freedesktop/secrets/aliases/default',
        'org.freedesktop.DBus.Properties.Get',
        'string:org.freedesktop.Secret.Collection',
        'string:Locked',
      ]).timeout(const Duration(seconds: 3));
      if (r.exitCode != 0) {
        // A daemon that does not answer; else no default keyring yet
        // (libsecret creates it on the first write).
        const noReply = 'Did not receive a reply'; // l10n-ignore
        return '${r.stderr}'.contains('NoReply') ||
            '${r.stderr}'.contains(noReply);
      }
      return '${r.stdout}'.contains('boolean true');
    } on TimeoutException {
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> read(String key) async {
    if (!_broken && await _available()) {
      try {
        return await _storage.read(key: key).timeout(callTimeout);
      } catch (e) {
        _broken = true;
        debugPrint('SecureStore unavailable, using memory: $e');
      }
    }
    return _memory[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    if (!_broken && await _available()) {
      try {
        if (value == null) {
          await _storage.delete(key: key).timeout(callTimeout);
        } else {
          await _storage.write(key: key, value: value).timeout(callTimeout);
        }
        return;
      } catch (e) {
        _broken = true;
        debugPrint('SecureStore unavailable, using memory: $e');
      }
    }
    if (value == null) {
      _memory.remove(key);
    } else {
      _memory[key] = value;
    }
  }
}

class MemorySecureStore implements SecureStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}
