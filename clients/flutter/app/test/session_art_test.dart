// SPDX-License-Identifier: MPL-2.0
//
// The picture of what plays for MPRIS (DSN-078): a file of this computer,
// never an address.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart' show ArtworkCache;
import 'package:kinolune/integration/player.dart' show SystemMediaSession;
import 'package:kinolune/platform/session_art.dart';
import 'package:pa_player/pa_player.dart'
    show MediaSessionClaim, MediaSessionInfo, MediaSessionKind;

class _Cache implements ArtworkCache {
  @override
  String? cached(String url, {int? width}) => null;
  @override
  Future<String?> resolve(String url, {int? width}) async =>
      url.endsWith('gone.jpg') ? null : '/cache/${url.split('/').last}';
  @override
  String? cachedScreen(String url, {required int width}) => null;
  @override
  Future<String?> resolveScreen(String url, {required int width}) async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/session-art');

  late Directory dir;
  late List<Object?> art;
  late SessionArt pictures;
  late MediaSessionClaim claim;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('art');
    art = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method == 'update') art.add((c.arguments as Map)['artworkUri']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final session = SystemMediaSession(channel: channel, enabled: true);
    pictures = SessionArt(
      session: session,
      supported: true,
      cacheFolder: () async => dir,
      cache: _Cache.new,
      render: (_) async => Uint8List.fromList([7]),
    )..start();
    claim = session.claim((_, _) {});
  });
  tearDown(() {
    pictures.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<Object?> plays(String uri) async {
    claim.update(
      MediaSessionInfo(
        kind: MediaSessionKind.video,
        title: uri,
        artworkUri: uri,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return art.last;
  }

  test('a picture of the internet comes from the cache', () async {
    expect(await plays('https://img.example/p.jpg'), '/cache/p.jpg');
    expect(art, [null, '/cache/p.jpg'], reason: 'the address is never told');
    expect(await plays('https://img.example/gone.jpg'), isNull);
    expect(await plays('/home/me/cover.jpg'), '/home/me/cover.jpg');
  });

  test('one of a source on the network gets a file of its own', () async {
    final first = await plays('http://127.0.0.1:4000/token/a.jpg');
    expect(first, startsWith('${dir.path}/now-playing/'));
    expect(first, isNot(contains('token')));
    expect(File(first! as String).readAsBytesSync(), [7]);
    final second = await plays('http://127.0.0.1:4000/token/b.jpg');
    expect(second, isNot(first));
    expect(File(first as String).existsSync(), isFalse);
    expect(art.whereType<String>().where((a) => a.contains('http')), isEmpty);
  });
}
