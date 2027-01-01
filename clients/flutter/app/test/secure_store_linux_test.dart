// SPDX-License-Identifier: MPL-2.0
//
// BUG-677: Linux without an open keyring (automatic login, a window manager
// of its own) keeps the sign-in over a restart, in the store of the core.

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/services/secure_store.dart';

class _Core implements CoreSecrets {
  final values = <String, String>{};
  bool works = true;

  @override
  Future<String?> get(String key) async {
    if (!works) throw StateError('timeout');
    return values[key];
  }

  @override
  Future<void> set(String key, String value) async {
    if (!works) throw StateError('timeout');
    // `MAX_SECRET_LEN` and `MAX_KEY_LEN` of pa-secrets.
    expect(value.length, lessThanOrEqualTo(1280));
    expect(key, matches(RegExp(r'^[A-Za-z0-9._:@-]{1,128}$')));
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _Keyring extends Fake implements FlutterSecureStorage {
  final values = <String, String>{};
  bool works = true;

  @override
  dynamic noSuchMethod(Invocation i) {
    if (!works) return Future<String?>.error(StateError('no keyring'));
    final key = i.namedArguments[#key] as String;
    switch (i.memberName) {
      case #read:
        return Future<String?>.value(values[key]);
      case #write:
        values[key] = i.namedArguments[#value] as String;
      case #delete:
        values.remove(key);
    }
    return Future<void>.value();
  }
}

void main() {
  late _Core core;
  late _Keyring keyring;

  setUp(() {
    core = _Core();
    keyring = _Keyring();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// A start of the app.
  PlatformSecureStore start({required bool open}) =>
      PlatformSecureStore(storage: keyring, keyringWorks: () async => open)
        ..coreOpened(core);

  final session = '{"token":"${'т' * 3000}"}';

  test('the sign-in is there after a restart without a keyring', () async {
    await start(open: false).write('session', session);
    expect(keyring.values, isEmpty);
    expect(await start(open: false).read('session'), session);

    // A shorter one leaves nothing of the longer behind.
    await start(open: false).write('session', 'short');
    expect(core.values, hasLength(1));
    expect(await start(open: false).read('session'), 'short');
  });

  test('it moves to the keyring once that is open', () async {
    keyring.values['session'] = 'older';
    await start(open: false).write('session', session);
    final store = start(open: true);
    expect(await store.read('session'), session);
    expect(keyring.values['session'], session);
    expect(core.values, isEmpty);
    expect(await store.read('session'), session);
  });

  test('a sign-out without the keyring holds when it is open again', () async {
    await start(open: true).write('session', session);
    await start(open: false).write('session', null);
    expect(await start(open: false).read('session'), isNull);
    expect(await start(open: true).read('session'), isNull);
    expect(keyring.values, isEmpty);
    expect(core.values, isEmpty);
  });

  test('a keyring that fails on the way hands over to the core', () async {
    final store = start(open: true);
    keyring.works = false;
    await store.write('session', session);
    expect(await store.read('session'), session);
    expect(await start(open: false).read('session'), session);
  });

  test('with neither, a secret lives as long as the session', () async {
    final store = start(open: false);
    core.works = false;
    await store.write('k', 'v');
    expect(await store.read('k'), 'v');

    final alone = PlatformSecureStore(
      storage: keyring,
      keyringWorks: () async => false,
    )..coreOpened(null);
    await alone.write('k', 'v');
    expect(await alone.read('k'), 'v');
  });

  test('a read before the core is open waits for it', () async {
    await start(open: false).write('session', session);
    final store = PlatformSecureStore(
      storage: keyring,
      keyringWorks: () async => false,
    );
    final read = store.read('session');
    store.coreOpened(core);
    expect(await read, session);
  });

  test('the default keyring in the answer of the Secret Service', () {
    String reply(String path) =>
        'method return time=1 sender=:1.5 -> destination=:1.9 serial=7\n'
        '   object path "$path"\n';
    const login = '/org/freedesktop/secrets/collection/login';
    expect(PlatformSecureStore.defaultKeyringPath(reply(login)), login);
    expect(PlatformSecureStore.defaultKeyringPath(reply('/')), isNull);
    expect(PlatformSecureStore.defaultKeyringPath(''), isNull);
  });

  test('the other systems do not wait for the core', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final store = PlatformSecureStore(
      storage: keyring,
      keyringWorks: () async => true,
    );
    await store.write('k', 'v');
    expect(await store.read('k'), 'v');
    expect(core.values, isEmpty);
  });
}
