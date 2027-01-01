// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Secrets of the app (the account, the TMDB key) in the platform keystore:
/// Android Keystore-backed storage, libsecret on Linux. If the keyring of
/// Linux is missing, locked or silent, they go to the secret store of the
/// core, which has an encrypted file for that (BUG-677). Without the core
/// they are kept in memory for the session only. On iPhone and iPad
/// ([KeychainSecureStore]) and on a Mac a call that fails throws
/// [SecureStoreException] instead: the keychain is there, it only cannot
/// answer now (BUG-259, BUG-494).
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
/// was. [code]: `locked` (the device is locked), `timeout`, `denied` (the
/// person pressed Deny on a Mac: not asked again by itself), `unavailable`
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

/// BUG-259: the Keychain of iPhone and iPad, over the app's runner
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

/// BUG-259: what the app loads from the [SecureStore] at its start. A load
/// the keychain refused waits here, and runs [again] when the app comes to
/// the front.
class SecretLoads {
  final _missed = <String, Future<void> Function()>{};

  /// Missed loads the person said no to: [again] does not ask once more.
  final _denied = <String>{};
  int _fronts = 0;

  /// Whether the load [name] still waits for the keychain.
  bool isMissed(String name) => _missed.containsKey(name);

  /// The user has set [name] anew: nothing is left to read for it.
  void settle(String name) {
    _missed.remove(name);
    _denied.remove(name);
  }

  /// Runs [load]. A [SecureStoreException] keeps it for [again]; other
  /// errors go to the caller.
  Future<void> run(String name, Future<void> Function() load) async {
    while (true) {
      final fronts = _fronts;
      try {
        await load();
        settle(name);
        return;
      } on SecureStoreException catch (e) {
        debugPrint('Secrets for $name not read: $e');
        if (e.code == 'denied') {
          _missed[name] = load;
          _denied.add(name);
          return;
        }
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
    final missed = Map.of(_missed)
      ..removeWhere((name, _) => _denied.contains(name));
    missed.keys.forEach(_missed.remove);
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

/// BUG-677: the secret store of the core (CORE-007), for the secrets of the
/// app that the keyring of Linux does not take.
abstract class CoreSecrets {
  Future<String?> get(String key);
  Future<void> set(String key, String value);
  Future<void> delete(String key);
}

/// A secret of any length in [CoreSecrets], which takes 1280 bytes at most
/// (the Credential Manager of Windows): the session of the account is longer.
@visibleForTesting
class CoreSecretParts {
  const CoreSecretParts(this._core);

  final CoreSecrets _core;

  static const _size = 1200;

  static String _name(String key, int part) =>
      part == 0 ? 'app:$key' : 'app:$key:$part';

  /// How many parts, and the first of them; null: nothing is kept.
  Future<(int, String)?> _first(String key) async {
    final raw = await _core.get(_name(key, 0));
    if (raw == null) return null;
    final at = raw.indexOf(';');
    final count = at < 0 ? null : int.tryParse(raw.substring(0, at));
    return count == null ? null : (count, raw.substring(at + 1));
  }

  /// Null: nothing is kept. `removed`: the app removed the secret while the
  /// keyring was away, which may still have it.
  Future<({String? value, bool removed})?> read(String key) async {
    final first = await _first(key);
    if (first == null) return null;
    final (count, head) = first;
    if (count == 0) return (value: null, removed: true);
    final all = StringBuffer(head);
    for (var i = 1; i < count; i++) {
      final part = await _core.get(_name(key, i));
      if (part == null) return null;
      all.write(part);
    }
    try {
      return (value: utf8.decode(base64.decode('$all')), removed: false);
    } on FormatException {
      return null;
    }
  }

  /// [value] null: remembers that the secret was removed.
  Future<void> write(String key, String? value) async {
    final before = (await _first(key))?.$1 ?? 0;
    final text = value == null ? '' : base64.encode(utf8.encode(value));
    final parts = [
      if (value != null)
        for (var i = 0; i == 0 || i < text.length; i += _size)
          text.substring(i, math.min(i + _size, text.length)),
    ];
    // The first one counts the others, so it is the last to be written.
    for (var i = 1; i < parts.length; i++) {
      await _core.set(_name(key, i), parts[i]);
    }
    await _core.set(
      _name(key, 0),
      '${parts.length};${parts.firstOrNull ?? ''}',
    );
    for (var i = math.max(1, parts.length); i < before; i++) {
      await _core.delete(_name(key, i));
    }
  }

  Future<void> forget(String key) async {
    final count = (await _first(key))?.$1;
    if (count == null) return;
    await _core.delete(_name(key, 0));
    for (var i = 1; i < count; i++) {
      await _core.delete(_name(key, i));
    }
  }
}

/// Every platform except iPhone and iPad.
class PlatformSecureStore implements SecureStore {
  /// [storage], [keyringWorks]: for tests.
  PlatformSecureStore({
    FlutterSecureStorage? storage,
    Future<bool> Function()? keyringWorks,
  }) : _storage =
           storage ??
           const FlutterSecureStorage(
             mOptions: MacOsOptions(usesDataProtectionKeychain: false),
           ),
       _keyringWorks = keyringWorks ?? _probeSecretService;

  /// Longest wait for the keystore; libsecret can wait forever for an
  /// unlock prompt (CORE-007).
  static const callTimeout = Duration(seconds: 5);

  /// macOS (PKG-019): the login keychain. The data protection keychain needs
  /// a keychain-access-groups entitlement tied to a Team ID, which the
  /// ad-hoc signed GitHub build does not have.
  final FlutterSecureStorage _storage;
  final Future<bool> Function() _keyringWorks;

  /// On a Mac: the calls the keychain has not answered yet, or whose answer
  /// nobody took. It waits while the person types the password, so a caller
  /// that gave up finds the answer here, without a second question (BUG-494).
  final _reads = <String, Future<String?>>{};
  final _writes = <String, ({String? value, Future<void> done})>{};

  /// Calls that are over their time and still not answered.
  final _stuck = <Future<Object?>>{};

  static bool get _mac =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  final _memory = <String, String>{};
  bool _broken = false;
  Future<bool>? _probe;

  /// libsecret aborts the process (uncatchable C++ exception) when no Secret
  /// Service is running, so on Linux check D-Bus for one first.
  Future<bool> _available() => _probe ??= _keyringWorks();

  /// BUG-677: the store of the core, once it is open. Only Linux needs it:
  /// the other systems always have a keychain.
  final _core = Completer<CoreSecretParts?>();

  /// Longer than the start waits for the store of the core.
  static const coreWaitsAtMost = Duration(seconds: 25);

  /// The store of the core is open; null: it will not be.
  void coreOpened(CoreSecrets? core) {
    if (_core.isCompleted) return;
    _core.complete(core == null ? null : CoreSecretParts(core));
  }

  Future<CoreSecretParts?> _kept() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return null;
    return _core.future.timeout(coreWaitsAtMost, onTimeout: () => null);
  }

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
          if (!await _defaultKeyringOpen()) {
            debugPrint(
              'The default keyring is not open: secrets go to '
              'the store of the core.',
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
      'No Secret Service on D-Bus: secrets go to the store of the core.',
    );
    return false;
  }

  /// Whether libsecret can take a secret now. It runs on the UI thread and
  /// waits for an unlock prompt when the keyring is locked; on a headless or
  /// HTPC session that prompt never comes and the app freezes (CORE-007).
  /// An error of the Secret Service even ends the app: the plugin throws
  /// where nobody catches (BUG-677). So the keyring counts as open only when
  /// it says so. Asking for the alias and `Locked` never prompts.
  static Future<bool> _defaultKeyringOpen() async {
    final alias = await _askSecretService('/org/freedesktop/secrets', [
      'org.freedesktop.Secret.Service.ReadAlias',
      'string:default',
    ]);
    final path = alias == null ? null : defaultKeyringPath(alias);
    if (path == null) return false;
    final locked = await _askSecretService(path, [
      'org.freedesktop.DBus.Properties.Get',
      'string:org.freedesktop.Secret.Collection',
      'string:Locked',
    ]);
    return locked != null && locked.contains('boolean false');
  }

  /// The default keyring in the answer to `ReadAlias`; null: there is none
  /// yet, and making one asks for a password.
  @visibleForTesting
  static String? defaultKeyringPath(String reply) {
    final path = RegExp('object path "([^"]+)"').firstMatch(reply)?.group(1);
    return path == '/' ? null : path;
  }

  /// The answer; null: an error, or none in time.
  static Future<String?> _askSecretService(
    String path,
    List<String> call,
  ) async {
    try {
      final r = await Process.run('dbus-send', [
        '--session',
        '--print-reply',
        '--reply-timeout=2000',
        '--dest=org.freedesktop.secrets',
        path,
        ...call,
      ]).timeout(const Duration(seconds: 3));
      return r.exitCode == 0 ? '${r.stdout}' : null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _readMac(String key) async {
    // The keychain answers one call at a time: behind a stuck one there is
    // nothing to wait for.
    final wait = _stuck.isEmpty ? callTimeout : Duration.zero;
    final asked = _reads[key] ??= _storage.read(key: key);
    return _answer(asked, wait, () {
      if (identical(_reads[key], asked)) _reads.remove(key);
    });
  }

  Future<void> _writeMac(String key, String? value) async {
    _reads.remove(key); // What was read before is old now.
    var asked = _writes[key];
    if (asked == null || asked.value != value) {
      asked = _writes[key] = (
        value: value,
        done: value == null
            ? _storage.delete(key: key)
            : _storage.write(key: key, value: value),
      );
    }
    final done = asked.done;
    await _answer(done, callTimeout, () {
      if (identical(_writes[key]?.done, done)) _writes.remove(key);
    });
  }

  /// Waits for [asked]; [taken] runs once it has answered.
  Future<T> _answer<T>(
    Future<T> asked,
    Duration wait,
    VoidCallback taken,
  ) async {
    try {
      final value = await asked.timeout(wait);
      taken();
      return value;
    } on TimeoutException {
      if (_stuck.add(asked)) {
        void over(Object? _) => _stuck.remove(asked);
        unawaited(asked.then<void>(over, onError: over));
      }
      throw const SecureStoreException('timeout');
    } on PlatformException catch (e) {
      taken();
      // errSecUserCanceled, errSecAuthFailed.
      final denied = e.details == -128 || e.details == -25293;
      throw SecureStoreException(denied ? 'denied' : 'failed', e.message);
    } catch (e) {
      taken();
      throw SecureStoreException('failed', '$e');
    }
  }

  @override
  Future<String?> read(String key) async {
    if (_mac) return _readMac(key);
    final core = await _kept();
    // What the core has is newer: it came while the keyring was away.
    ({String? value, bool removed})? kept;
    try {
      kept = await core?.read(key);
    } catch (e) {
      debugPrint('The store of the core did not answer: $e');
    }
    if (!_broken && await _available()) {
      try {
        if (kept == null) {
          return await _storage.read(key: key).timeout(callTimeout);
        }
        await _toKeyring(key, kept.value);
        await core!.forget(key);
      } catch (e) {
        _away(e);
      }
    }
    return kept == null ? _memory[key] : kept.value;
  }

  @override
  Future<void> write(String key, String? value) async {
    if (_mac) return _writeMac(key, value);
    final core = await _kept();
    if (!_broken && await _available()) {
      try {
        await _toKeyring(key, value);
        _memory.remove(key);
        try {
          await core?.forget(key);
        } catch (e) {
          debugPrint('The store of the core did not answer: $e');
        }
        return;
      } catch (e) {
        _away(e);
      }
    }
    try {
      if (core != null) return await core.write(key, value);
    } catch (e) {
      debugPrint('The store of the core did not take a secret: $e');
    }
    if (value == null) {
      _memory.remove(key);
    } else {
      _memory[key] = value;
    }
  }

  Future<void> _toKeyring(String key, String? value) =>
      (value == null
              ? _storage.delete(key: key)
              : _storage.write(key: key, value: value))
          .timeout(callTimeout);

  void _away(Object e) {
    _broken = true;
    debugPrint('The keyring is not used any more in this session: $e');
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
