// SPDX-License-Identifier: MPL-2.0
//
// SUB-012 live: one device of the cloud end-to-end run (tools/qa/cloud).
// The app's own code without its screens: the real Rust core (library, LAN
// family, secret store, device key), the real account controller over HTTP
// and the real cloud sync controller. tools/qa/cloud/e2e.py starts one such
// process per device, tells it what to do over loopback HTTP
// (`POST / {"op": …}`) and checks the answers.
//
// Not part of the test suite (the file name does not end in `_test`): it
// needs a running backend. Environment:
//   PA_CLOUD_DIR      the device's data folder (kept between starts)
//   PA_CLOUD_NAME     its name in the family
//   PA_CLOUD_BACKEND  the account backend
//   PA_CLOUD_PORT     where it takes commands (127.0.0.1)
//   PA_CLOUD_EVERY    seconds between the fallback rounds
@Timeout(Duration(hours: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/device_keys.dart';
import 'package:kinolune/account/photo_square.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/twitch_auth_sync.dart';
import 'package:pa_core/pa_core.dart';

import '../support/file_keystore.dart';
import '../support/native_library.dart';

String _env(String name, [String? or]) =>
    Platform.environment[name] ??
    or ??
    (throw StateError('$name is not set; run tools/qa/cloud/e2e.py'));

/// The app's secrets in the core's store of this device.
class _CoreSecureStore implements SecureStore {
  @override
  Future<String?> read(String key) => secretGet(key: key);

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      await secretDelete(key: key);
    } else {
      await secretSet(key: key, value: value);
    }
  }
}

/// A file with content of its own; the same film on every device.
void _film(String path, int seed) {
  final f = File(path);
  if (f.existsSync()) return;
  f.createSync(recursive: true);
  f.writeAsBytesSync([for (var i = 0; i < 150000; i++) (i * 31 + seed) & 0xff]);
}

class _Device {
  _Device(this.library, this.sync, this.account, this.cloud);

  final CoreLibrary library;
  final CoreDeviceSync sync;
  final AccountController account;
  final CloudSyncController cloud;
  CoreTwitchAuthSyncService? twitch;
  CoreSources? sources;
  int? home;
  Future<bool>? signingIn;

  /// The remote's frames that arrived (SUB-039), until asked for.
  final List<RemoteControlFrame> remote = [];
  late final CoreChatHistory chat = CoreChatHistory.open(
    library_: library,
    smallDevice: false,
    options: const CoreChatOptions(
      cacheDir: '',
      devicePixelRatio: 1,
      dark: true,
      animate: false,
      flushMs: 50,
      thirdPartyEmotes: false,
    ),
  );

  static const _films = ['First Film 1999', 'Second Film 2004'];

  static Future<_Device> open(Directory dir, String name) async {
    await openFileKeystore(dir);
    for (final (i, f) in _films.indexed) {
      _film('${dir.path}/media/Movies/$f.mkv', i + 2);
    }
    final fresh = !File('${dir.path}/library.db').existsSync();
    final library = await CoreLibrary.open(path: '${dir.path}/library.db');
    if (fresh) {
      await library.addSource(
        kind: 'local',
        name: 'Media',
        location: '${dir.path}/media',
      );
      await library.scan().last;
    }
    // As the app does at start, before the sync: the sources of the other
    // devices need the secret store.
    await library.connectSources(dataDir: dir.path);
    final sync = await CoreDeviceSync.open(
      library: library,
      dataDir: '${dir.path}/sync',
      deviceName: name,
      deviceClass: CoreDeviceClass.desktop,
      loopback: true,
    );
    // As the app does at start: the family's keys, if this device has one.
    await sync.start();
    final account = AccountController(
      backend: HttpAccountBackend(Uri.parse(_env('PA_CLOUD_BACKEND'))),
      store: _CoreSecureStore(),
      entitlements: const CoreEntitlements(),
      deviceKeys: const CoreDeviceKeys(),
      platform: Platform.operatingSystem,
    );
    await account.restore();
    final cloud = CloudSyncController.forAccount(
      sync,
      account,
      every: Duration(seconds: int.parse(_env('PA_CLOUD_EVERY', '300'))),
    );
    await cloud.load();
    final d = _Device(library, sync, account, cloud);
    sync.events.listen((e) {
      if (e.remote case final frame?) d.remote.add(frame);
    });
    final signedIn = File('${dir.path}/twitch-account').existsSync();
    if (signedIn) await d.openTwitch(dir);
    return d;
  }

  Future<void> openTwitch(Directory dir) async {
    final t = await CoreTwitch.open(
      dbPath: '${dir.path}/library.db',
      dataDir: dir.path,
      clientId: 'kinolunetestclientid0000000000',
    );
    twitch?.dispose();
    twitch = await CoreTwitchAuthSyncService.open(
      library: library,
      twitch: t,
      events: sync.events,
    );
  }

  Future<String> film(int n) async => (await library.movies())
      .firstWhere((m) => m.title.contains(_films[n].split(' ').first))
      .id;

  /// SUB-042: the photo of the account as the app has it now; [middle] is
  /// its colour (RGB) in the middle of the upper and of the lower half.
  Future<Map<String, Object?>> photo() async {
    final photo = account.avatar;
    final bytes = photo.bytes;
    final middle = <List<int>>[];
    var size = '';
    if (bytes != null) {
      final codec = await ui.instantiateImageCodec(bytes);
      final image = (await codec.getNextFrame()).image;
      size = '${image.width}x${image.height}';
      final px = (await image.toByteData())!;
      for (final y in [image.height ~/ 4, image.height * 3 ~/ 4]) {
        final at = (y * image.width + image.width ~/ 2) * 4;
        middle.add([for (var i = 0; i < 3; i++) px.getUint8(at + i)]);
      }
      image.dispose();
      codec.dispose();
    }
    return {
      'supported': photo.supported,
      'exists': photo.exists,
      'jpeg': bytes != null && bytes[0] == 0xFF && bytes[1] == 0xD8,
      'size': size,
      'middle': middle,
    };
  }

  Future<CoreSources> openSources(Directory dir) async {
    if (sources case final open?) return open;
    return sources = await CoreSources.open(
      dbPath: '${dir.path}/library.db',
      dataDir: dir.path,
    );
  }

  Map<String, Object?> step() => {
    'step': cloud.step?.name,
    'keys': cloud.keys,
    'asks': cloud.asks,
    'failed': cloud.keysFailed,
    'on': cloud.state.enabled,
  };

  Map<String, Object?> state() => {
    'phase': account.phase.name,
    'account': account.account?.id,
    'plan': account.subscription.plan,
    'features': account.allowedFeatures,
    'ban': account.account?.ban?.reason,
    'error': account.error,
    'device': account.deviceId,
    'device_error': account.deviceError,
    'cloud': {
      'on': cloud.state.enabled,
      'last': cloud.state.lastSync?.millisecondsSinceEpoch,
      'error': cloud.state.error?.name,
      'devices': cloud.state.devices,
      'read_only': cloud.state.readOnly,
      'blocked': cloud.blocked,
      'busy': cloud.busy,
    },
  };
}

void main() {
  test('device', () async {
    await RustLib.init(externalLibrary: openBuiltCoreLibrary());
    final dir = Directory(_env('PA_CLOUD_DIR'))..createSync(recursive: true);
    final d = await _Device.open(dir, _env('PA_CLOUD_NAME'));

    Future<Object?> run(Map<String, Object?> c) async {
      switch (c['op']) {
        case 'state':
          return d.state();
        case 'sign_in':
          final opened = Completer<String>();
          d.signingIn = d.account.signIn(AccountProvider.google, (url) async {
            opened.complete('$url');
            return true;
          });
          final url = await opened.future.timeout(const Duration(seconds: 20));
          return {'url': url, 'code': d.account.pendingCode};
        case 'sign_in_done':
          return {'ok': await d.signingIn, ...d.state()};
        case 'sign_out':
          await d.account.signOut();
          return d.state();
        case 'refresh':
          await d.account.refresh();
          return d.state();
        case 'photo':
          return d.photo();
        case 'photo_page':
          // What opening the account page does.
          d.account.avatar.lookNow();
          return null;
        case 'photo_set':
          // What choosing a file does, after the system's file window.
          try {
            final file = await readPhoto(File('${c['file']}').openRead());
            final square = await squarePhoto(file);
            return {'saved': await d.account.avatar.set(square)};
          } on PhotoException catch (e) {
            return {'problem': e.problem.name};
          } on AccountException catch (e) {
            return {'error': e.code};
          }
        case 'photo_remove':
          try {
            return {'removed': await d.account.avatar.remove()};
          } on AccountException catch (e) {
            return {'error': e.code};
          }
        case 'export':
          final data = await d.account.exportData();
          return data == null ? null : jsonDecode(utf8.decode(data));
        case 'delete_account':
          return {'ok': await d.account.deleteAccount(), ...d.state()};
        case 'redeem':
          try {
            return {'until': await d.account.redeemGift('${c['code']}')};
          } on AccountException catch (e) {
            return {'error': e.code};
          }
        case 'invite':
          return {'qr': (await d.sync.invite()).qr};
        case 'join':
          return {'joined': (await d.sync.join('${c['qr']}')).name};
        case 'family':
          return [for (final x in d.sync.core.devices()) x.name];
        case 'devices':
          return {
            for (final x in d.sync.devices().where((x) => !x.thisDevice))
              x.name: {'online': x.online, 'away': x.away},
          };
        case 'remote_send':
          final to = c['to'];
          return d.sync.sendRemote(
            RemoteFrameKind.values.byName('${c['kind']}'),
            '${c['body']}',
            to: to == null
                ? null
                : d.sync.devices().firstWhere((x) => x.name == to).id,
          );
        case 'remote_got':
          final got = [
            for (final f in d.remote)
              {'kind': f.kind.name, 'from': f.deviceName, 'body': f.body},
          ];
          d.remote.clear();
          return got;
        case 'unpair':
          final id = d.sync.core
              .devices()
              .firstWhere((x) => x.name == c['name'])
              .deviceId;
          await d.sync.unpair(id);
          return null;
        case 'cloud':
          await d.cloud.setEnabled(c['on'] == true);
          return d.state();
        case 'round':
          await d.cloud.runNow();
          // One may have been running for a change already.
          while (d.cloud.busy) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          return d.state();
        case 'profile_add':
          await d.library.createProfile(
            settings: CoreProfileSettings(
              name: '${c['name']}',
              isKid: false,
              ratingCountry: 'US',
              hideUnrated: false,
              hideArtwork: false,
              restrictFolders: false,
            ),
          );
          return null;
        case 'profiles':
          return [for (final p in await d.library.profiles()) p.name];
        case 'watch':
          return d.library.saveProgress(
            itemId: await d.film(c['film']! as int),
            positionMs: c['ms']! as int,
            durationMs: 8160000,
            updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            watched: false,
          );
        case 'progress':
          final p = await d.library.progress(
            itemId: await d.film(c['film']! as int),
          );
          return p?.positionMs.toInt();
        case 'twitch_open':
          // As after a sign-in on this device: the pair in the secret
          // store and the account's id next to the database.
          if (c['pair'] case final Map<String, Object?> pair) {
            final id = '${pair['user_id']}';
            await secretSet(key: 'twitch.tokens:$id', value: jsonEncode(pair));
            File('${dir.path}/twitch-account').writeAsStringSync(id);
          }
          await d.openTwitch(dir);
          await d.twitch!.reconcile();
          return null;
        case 'twitch':
          final s = d.twitch?.state.value;
          return {'login': s?.login, 'here': s?.signedInHere};
        case 'twitch_pair':
          return secretGet(key: 'twitch.tokens:${c['user_id']}');
        case 'chat_sync':
          await d.chat.setSync(sync_: c['on'] == true);
          return null;
        case 'chat':
          // TWI-053: what the history pages of the app read.
          final status = await d.chat.status();
          final found = await d.chat.search(
            query: '${c['query'] ?? ''}',
            filter: const CoreHistoryFilter(),
            limit: 100,
          );
          return {
            'people': [
              for (final p in await d.chat.people(query: '', limit: 100))
                p.login,
            ],
            'found': [for (final l in found) l.id],
            'lines': status.lines.toInt(),
            'deleting': status.cloud.deleting,
            'error': status.cloud.error,
          };
        case 'chat_forget':
          await d.chat.forget(
            scope: CoreForgetScope.values.byName('${c['scope']}'),
            id: '',
            login: '${c['login'] ?? ''}',
            forever: false,
          );
          return null;
        case 'cloud_get':
          // Any request of the sync service, with this device's own rights.
          try {
            final r = await d.account.paidRequest(
              'sync',
              method: 'GET',
              path: '${c['path']}',
            );
            return {'status': r.status, 'body': base64Encode(r.body)};
          } on AccountException catch (e) {
            return {'error': e.code};
          }
        case 'push_register':
          try {
            await d.account.pushTarget('unifiedpush', '${c['url']}');
            return {'ok': true};
          } on AccountException catch (e) {
            return {'error': e.code};
          }
        case 'push_send':
          final sealed = d.sync.sealPush('${c['text']}');
          if (sealed == null) return {'error': 'unpaired'};
          try {
            final r = await d.account.paidRequest(
              'push',
              method: 'POST',
              path: 'v1/push/send',
              body: utf8.encode(jsonEncode({'sealed': sealed})),
            );
            return {'status': r.status, 'body': utf8.decode(r.body)};
          } on AccountException catch (e) {
            return {'error': e.code};
          }
        case 'push_open':
          return d.sync.openPush('${c['sealed']}');
        case 'patched':
          // SUB-033: the app says yes to itself; the server decides.
          const CoreEntitlements().grant(
            const CoreEntitlements().allFeatures(),
            null,
          );
          final services = <String, String>{};
          for (final s in ['relay', 'sync', 'push', 'proxy', 'ai']) {
            try {
              await d.account.serviceToken(s);
              services[s] = 'given';
            } on AccountException catch (e) {
              services[s] = e.code;
            }
          }
          final client = HttpClient();
          final req = await client.getUrl(
            Uri.parse('${_env('PA_CLOUD_BACKEND')}/v1/sync/files?dir=x'),
          );
          req.headers.set('authorization', 'Bearer kl2.forged.token');
          final res = await req.close();
          await res.drain<void>();
          client.close();
          return {
            'features': d.account.allowedFeatures,
            'services': services,
            'forged': res.statusCode,
          };
        case 'step':
          // SUB-051: how the account and this device stand.
          return d.step();
        case 'say':
          // What the person answers to that, or the switch of the account.
          switch (c['what']) {
            case 'agree':
              await d.cloud.agree();
            case 'move':
              await d.cloud.move();
            case 'alone':
              await d.cloud.alone();
            case 'look':
              await d.cloud.look();
            case 'keys':
              await d.cloud.setKeys(c['on'] == true);
            default:
              throw ArgumentError('say ${c['what']}');
          }
          return d.step();
        case 'nas_add':
          // A network folder with a password, shared to the other devices;
          // a real one for a check by hand, with what is in it.
          final nas = await (await d.openSources(dir)).create(
            input: CoreSourceInput(
              kind: 'smb',
              name: 'NAS',
              address: '${c['address'] ?? 'smb://nas.invalid/films'}',
              username: '${c['user'] ?? 'anna'}',
              password: '${c['password']}',
              options: await CoreSourceOptions.default_(),
              scanIntoLibrary: c['address'] != null,
              autoScan: false,
              enabled: true,
              sync_: 'password',
            ),
          );
          if (c['address'] != null) await d.library.scan().last;
          return nas.id;
        case 'nas':
          final all = await (await d.openSources(dir)).list();
          return [
            for (final s in all)
              if (s.kind == 'smb')
                {'name': s.name, 'user': s.username, 'password': s.hasPassword},
          ];
        case 'home_add':
          // SUB-011: the own server, added at home; it uses our relay.
          final sources = await d.openSources(dir);
          final server = await sources.kinoluneProbe(
            address: '${c['address']}',
          );
          final added = await sources.kinoluneAdd(
            address: server.address,
            fingerprint: server.fingerprint,
            user: 'Owner',
            password: '${c['password']}',
            name: 'Home',
          );
          d.home = added.id;
          await sources.kinoluneSetRemote(
            id: added.id,
            settings: const CoreKinoluneRemoteSettings(
              automatic: false,
              enabled: true,
              relay: 'plus',
            ),
          );
          final r = await sources.kinoluneCheckRemote(id: added.id);
          return {
            'mode': r.serverRelayMode,
            'transport': r.transport,
            'problem': r.problem,
          };
        case 'home_grant':
          try {
            final t = await d.account.serviceToken('relay');
            final g = await d.sources!.kinolunePlusRelayGrant(
              baseUrl: _env('PA_CLOUD_BACKEND'),
              accountId: d.account.account!.id,
              serviceToken: t.token,
            );
            return {'servers': g.servers, 'url': g.url};
          } on AccountException catch (e) {
            return {'error': e.code};
          } on SourcesError catch (e) {
            return {'error': e.code};
          }
        case 'home_list':
          // As after a change of the network.
          if (c['moved'] == true) await d.library.kinoluneNetworkChanged();
          try {
            final list = await d.sources!.listFolder(
              id: d.home!,
              dir: '${c['dir']}',
            );
            final r = await d.sources!.kinoluneRemote(id: d.home!);
            return {
              'names': [for (final e in list) e.name],
              'transport': r.transport,
              'relayed': r.relayed,
              'kbps': r.maxBitrateKbps,
            };
          } on SourcesError catch (e) {
            final r = await d.sources!.kinoluneRemote(id: d.home!);
            return {'error': e.code, 'problem': r.problem};
          }
        case 'relay_token':
          try {
            final t = await d.account.serviceToken('relay');
            return {'ok': t.token.isNotEmpty};
          } on AccountException catch (e) {
            return {'error': e.code};
          }
      }
      throw ArgumentError('unknown op ${c['op']}');
    }

    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      int.parse(_env('PA_CLOUD_PORT')),
    );
    final done = Completer<void>();
    server.listen((req) async {
      Object? answer;
      try {
        final c =
            jsonDecode(await utf8.decodeStream(req)) as Map<String, Object?>;
        if (c['op'] == 'quit') {
          req.response.write('{}');
          await req.response.close();
          done.complete();
          return;
        }
        answer = {'ok': await run(c)};
      } catch (e, s) {
        answer = {'failed': '$e', 'stack': '$s'};
      }
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(answer));
      await req.response.close();
    });
    await done.future;
    d.cloud.dispose();
    await server.close(force: true);
  }, timeout: const Timeout(Duration(hours: 2)));
}
