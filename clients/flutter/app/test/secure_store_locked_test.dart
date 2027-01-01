// SPDX-License-Identifier: MPL-2.0
//
// BUG-259: iOS starts the app in the background while the iPhone is locked.
// The keychain refuses then; nothing may be lost, nothing may pretend to be
// saved, and the secrets are there once the app comes to the front.

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';

import 'support/fake_trakt.dart';
import 'support/locking_secure_store.dart';

const _channel = MethodChannel('app.kinolune/secure_store');

final _refused = throwsA(isA<SecureStoreException>());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('the keychain of iPhone and iPad', () {
    final items = <String, String>{};
    String? error;
    var silent = false;

    setUp(() {
      items
        ..clear()
        ..['old'] = 'kept';
      error = null;
      silent = false;
      messenger.setMockMethodCallHandler(_channel, (call) async {
        if (silent) return Completer<Object?>().future;
        if (error case final code?) throw PlatformException(code: code);
        final args = call.arguments as Map<Object?, Object?>;
        final key = args['key']! as String;
        switch (call.method) {
          case 'load':
            return items[key];
          case 'save':
            items[key] = args['value']! as String;
            return null;
          case 'remove':
            return items.remove(key) != null;
        }
        throw MissingPluginException();
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    test('reads, writes and removes', () async {
      final store = KeychainSecureStore();
      expect(await store.read('old'), 'kept');
      expect(await store.read('new'), isNull);
      await store.write('new', 'v');
      expect(items['new'], 'v');
      await store.write('new', null);
      await store.write('new', null);
      expect(items.keys, ['old']);
    });

    test('a refusal is not remembered: the next call asks again', () async {
      final store = KeychainSecureStore();
      error = 'locked';
      await expectLater(
        store.read('old'),
        throwsA(
          isA<SecureStoreException>().having((e) => e.code, 'code', 'locked'),
        ),
      );
      error = null;
      expect(await store.read('old'), 'kept');
    });

    test('a write that fails says so and changes nothing', () async {
      final store = KeychainSecureStore();
      for (final code in ['locked', 'failed']) {
        error = code;
        await expectLater(store.write('old', 'new'), _refused);
        await expectLater(store.write('old', null), _refused);
        error = null;
        expect(await store.read('old'), 'kept');
      }
    });

    test('a keychain that does not answer is a refusal too', () async {
      final store = KeychainSecureStore(
        callTimeout: const Duration(milliseconds: 10),
      );
      silent = true;
      await expectLater(store.read('old'), _refused);
      silent = false;
      expect(await store.read('old'), 'kept');
    });

    test('a build without a keychain keeps secrets for the session', () async {
      final store = KeychainSecureStore();
      error = 'unavailable';
      expect(await store.read('k'), isNull);
      await store.write('k', 'v');
      expect(await store.read('k'), 'v');
      await store.write('k', null);
      expect(await store.read('k'), isNull);
    });

    test('a channel that is not attached yet is a refusal', () async {
      final store = KeychainSecureStore();
      messenger.setMockMethodCallHandler(
        _channel,
        (_) async => throw MissingPluginException(),
      );
      await expectLater(store.read('old'), _refused);
      await expectLater(store.write('old', 'new'), _refused);
    });

    test('only iPhone and iPad use it', () {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final p in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = p;
        expect(
          platformSecureStore(),
          p == TargetPlatform.iOS
              ? isA<KeychainSecureStore>()
              : isA<PlatformSecureStore>(),
        );
      }
    });
  });

  // BUG-494: a person types the password of the keychain, or presses Deny.
  group('the keychain of a Mac', () {
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final items = <String, String>{};
    final asked = <String>[];
    Completer<void>? question;
    int? refusal;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      items
        ..clear()
        ..['old'] = 'kept';
      asked.clear();
      question = null;
      refusal = null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map<Object?, Object?>;
        final key = args['key']! as String;
        asked.add('${call.method} $key');
        await question?.future;
        if (refusal case final status?) {
          throw PlatformException(
            code: 'Unexpected security result code',
            details: status,
          );
        }
        switch (call.method) {
          case 'read':
            return items[key];
          case 'write':
            items[key] = args['value']! as String;
          case 'delete':
            items.remove(key);
        }
        return null;
      });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    Matcher refusedWith(String code) => throwsA(
      isA<SecureStoreException>().having((e) => e.code, 'code', code),
    );

    test('a late answer is taken without a second question', () {
      fakeAsync((async) {
        final store = PlatformSecureStore();
        question = Completer();
        Object? error;
        void failed(Object e) {
          error = e;
        }

        store.read('old').then((_) {}, onError: failed);
        async.elapse(const Duration(seconds: 6));
        expect((error as SecureStoreException?)?.code, 'timeout');
        // Behind the open question the others do not hold the start up.
        error = null;
        store.read('other').then((_) {}, onError: failed);
        async.elapse(const Duration(milliseconds: 10));
        expect((error as SecureStoreException?)?.code, 'timeout');

        question!.complete();
        async.flushMicrotasks();
        String? value;
        store.read('old').then((v) => value = v);
        async.elapse(const Duration(milliseconds: 10));
        expect(value, 'kept');
        expect(asked, ['read old', 'read other']);
        // Then it is asked anew.
        store.read('old');
        async.elapse(const Duration(milliseconds: 10));
        expect(asked.last, 'read old');
        expect(asked, hasLength(3));
      });
    });

    test('Deny is said, and the next call asks again', () async {
      final store = PlatformSecureStore();
      for (final status in [-128, -25293]) {
        refusal = status;
        await expectLater(store.read('old'), refusedWith('denied'));
      }
      refusal = -25291;
      await expectLater(store.read('old'), refusedWith('failed'));
      refusal = null;
      expect(await store.read('old'), 'kept');
    });

    test('a write that fails says so and pretends nothing', () async {
      final store = PlatformSecureStore();
      refusal = -128;
      await expectLater(store.write('old', 'new'), refusedWith('denied'));
      refusal = null;
      expect(await store.read('old'), 'kept');
      await store.write('old', 'new');
      expect(await store.read('old'), 'new');
      await store.write('old', null);
      expect(await store.read('old'), isNull);
    });
  });

  group('SecretLoads', () {
    test('what was denied is not asked again by itself', () async {
      final loads = SecretLoads();
      var ran = 0;
      await loads.run('a', () async {
        ran++;
        throw const SecureStoreException('denied');
      });
      expect(await loads.again(), isFalse);
      expect(ran, 1);
      expect(loads.isMissed('a'), isTrue);
      loads.settle('a');
      expect(loads.isMissed('a'), isFalse);
    });

    test('a missed load runs again, once it worked no more', () async {
      final loads = SecretLoads();
      var locked = true;
      var ran = 0;
      Future<void> load() async {
        ran++;
        if (locked) throw const SecureStoreException('locked');
      }

      await loads.run('a', load);
      expect(await loads.again(), isTrue);
      expect(ran, 2);
      locked = false;
      expect(await loads.again(), isTrue);
      expect(await loads.again(), isFalse);
      expect(ran, 3);
    });

    test('the app came to the front while the read was refused', () async {
      final loads = SecretLoads();
      final gate = Completer<void>();
      var ran = 0;
      final done = loads.run('a', () async {
        if (ran++ > 0) return;
        await gate.future;
        throw const SecureStoreException('locked');
      });
      expect(await loads.again(), isFalse);
      gate.complete();
      await done;
      expect(ran, 2);
    });

    test('other errors go to the caller', () async {
      final loads = SecretLoads();
      await expectLater(
        loads.run('a', () async => throw StateError('x')),
        throwsStateError,
      );
      expect(await loads.again(), isFalse);
    });
  });

  test('keys come to the library when the app comes to the front', () async {
    final store = LockingSecureStore();
    store.values
      ..[SecureStore.tmdbKey] = 'tmdb'
      ..[SecureStore.aiKey] = 'ai';
    store.locked = true;
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final preferences = MemoryPreferences();
    preferences.values
      ..[Preferences.aiMode] = AiFallbackMode.ownKey.name
      ..[Preferences.aiEndpoint] = 'https://ai.example.org/v1'
      ..[Preferences.aiModel] = 'model';
    final services = AppServices(
      library: library,
      secureStore: store,
      preferences: preferences,
    );
    await services.init();
    expect(store.refused, greaterThan(0));
    expect(await library.tmdbApiKey(), isNull);
    expect(services.aiFallback.value.mode, AiFallbackMode.off);

    // Still locked: nothing changes, nothing is given up.
    await services.readMissedSecrets();
    expect(await library.tmdbApiKey(), isNull);

    store.locked = false;
    await services.readMissedSecrets();
    expect(await library.tmdbApiKey(), 'tmdb');
    expect(services.aiFallback.value.mode, AiFallbackMode.ownKey);
    expect(services.aiFallback.value.apiKey, 'ai');
    expect(store.values[SecureStore.tmdbKey], 'tmdb');
  });

  // BUG-494: Deny at the start, then Allow on the page of the keys.
  test('a denied key works once the person reads it', () async {
    final store = LockingSecureStore()
      ..values[SecureStore.tmdbKey] = 'tmdb'
      ..locked = true
      ..code = 'denied';
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final services = AppServices(
      library: library,
      secureStore: store,
      preferences: MemoryPreferences(),
    );
    addTearDown(services.dispose);
    await services.init();
    store.locked = false;
    await services.readMissedSecrets();
    expect(await library.tmdbApiKey(), isNull);

    expect(await services.tmdbKey(), 'tmdb');
    expect(await library.tmdbApiKey(), 'tmdb');
  });

  test('Trakt is signed in again once the device is unlocked', () async {
    final trakt = FakeTrakt();
    final services = AppServices(
      library: FakeLibrary.demo(scanStepDelay: Duration.zero),
      secureStore: LockingSecureStore(),
      preferences: MemoryPreferences(),
      trakt: trakt,
    );
    addTearDown(services.dispose);
    await services.init();
    var told = 0;
    services.addListener(() => told++);

    await services.readMissedSecrets();
    expect(trakt.account.value, isNull);
    expect(trakt.syncs, 0);

    trakt.keptBack = 'anna';
    final before = told;
    await services.readMissedSecrets();
    expect(trakt.account.value, 'anna');
    expect(told, greaterThan(before));
    // What was watched meanwhile does not wait for the next sync.
    expect(trakt.syncs, 1);
    await services.readMissedSecrets();
    expect(trakt.syncs, 1);
  });

  test('an AI key that was not read is not removed by a blank field', () async {
    final store = LockingSecureStore();
    store.values[SecureStore.aiKey] = 'ai';
    store.locked = true;
    final preferences = MemoryPreferences();
    preferences.values
      ..[Preferences.aiMode] = AiFallbackMode.ownKey.name
      ..[Preferences.aiEndpoint] = 'https://ai.example.org/v1'
      ..[Preferences.aiModel] = 'model';
    final services = AppServices(
      library: FakeLibrary.demo(scanStepDelay: Duration.zero),
      secureStore: store,
      preferences: preferences,
    );
    await services.init();
    AiFallbackSettings blank(String endpoint) => AiFallbackSettings(
      mode: AiFallbackMode.ownKey,
      endpoint: endpoint,
      model: 'other',
      apiKey: '',
    );
    await expectLater(
      services.setAiFallback(blank('https://ai.example.org/v1')),
      _refused,
    );
    expect(preferences.values[Preferences.aiModel], 'model');

    store.locked = false;
    await services.setAiFallback(blank('https://ai.example.org/v1'));
    expect(store.values[SecureStore.aiKey], 'ai');
    expect(services.aiFallback.value.apiKey, 'ai');
    expect(preferences.values[Preferences.aiModel], 'other');

    // From now on the form shows the key: a blank field removes it.
    await services.setAiFallback(blank('https://ai.example.org/v1'));
    expect(store.values[SecureStore.aiKey], isNull);
  });

  test('an unread AI key never goes to another address', () async {
    final store = LockingSecureStore();
    store.values[SecureStore.aiKey] = 'ai';
    store.locked = true;
    final preferences = MemoryPreferences();
    preferences.values
      ..[Preferences.aiMode] = AiFallbackMode.ownKey.name
      ..[Preferences.aiEndpoint] = 'https://ai.example.org/v1'
      ..[Preferences.aiModel] = 'model';
    final services = AppServices(
      library: FakeLibrary.demo(scanStepDelay: Duration.zero),
      secureStore: store,
      preferences: preferences,
    );
    await services.init();
    store.locked = false;
    await services.setAiFallback(
      const AiFallbackSettings(
        mode: AiFallbackMode.ownKey,
        endpoint: 'https://other.example.org/v1',
        model: 'model',
      ),
    );
    expect(services.aiFallback.value.apiKey, isNull);
    expect(store.values[SecureStore.aiKey], isNull);
  });

  test('a key that is not saved is not used and not half saved', () async {
    final store = LockingSecureStore();
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final preferences = MemoryPreferences();
    final services = AppServices(
      library: library,
      secureStore: store,
      preferences: preferences,
    );
    await services.init();
    store.locked = true;
    await expectLater(services.setTmdbKey('tmdb'), _refused);
    expect(await library.tmdbApiKey(), isNull);
    await expectLater(
      services.setAiFallback(
        const AiFallbackSettings(
          mode: AiFallbackMode.ownKey,
          endpoint: 'https://ai.example.org/v1',
          model: 'model',
          apiKey: 'ai',
        ),
      ),
      _refused,
    );
    expect(preferences.values[Preferences.aiMode], isNull);
    expect(services.aiFallback.value.mode, AiFallbackMode.off);
  });
}
