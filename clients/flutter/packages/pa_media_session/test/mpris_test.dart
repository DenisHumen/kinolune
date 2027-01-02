// SPDX-License-Identifier: MPL-2.0
//
// PLAY-DSK-006: MPRIS against a bus of its own (package:dbus has a server).

import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_media_session/pa_media_session.dart';

Map<String, Object?> info({
  String id = 'm1',
  bool playing = true,
  int position = 60000,
  bool next = false,
}) => {
  'kind': 'video',
  'id': id,
  'title': 'The Quiet Orbit',
  'subtitle': 'Season 1',
  'album': null,
  'artworkUri': '/tmp/a poster.jpg',
  'durationMs': 600000,
  'positionMs': position,
  'playing': playing,
  'buffering': false,
  'ended': false,
  'rate': 1.0,
  'hasNext': next,
  'hasPrevious': false,
  'seekable': true,
};

void main() {
  late Directory dir;
  late DBusServer server;
  late DBusClient desktop;
  late DBusRemoteObject player;
  late MprisSession session;
  late List<(String, int?)> commands;
  var now = Duration.zero;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mpris');
    server = DBusServer();
    final address = await server.listenAddress(DBusAddress.unix(dir: dir));
    desktop = DBusClient(address);
    player = DBusRemoteObject(
      desktop,
      name: MprisSession.busName,
      path: DBusObjectPath('/org/mpris/MediaPlayer2'),
    );
    commands = [];
    now = Duration.zero;
    session = MprisSession(
      onCommand: (a, p) => commands.add((a, p?.inMilliseconds)),
      connect: () => DBusClient(address),
      clock: () => now,
    );
  });

  tearDown(() async {
    await session.clear();
    await desktop.close();
    await server.close();
    await dir.delete(recursive: true);
  });

  const iface = 'org.mpris.MediaPlayer2.Player';
  Future<void> call(String name, [List<DBusValue> values = const []]) async {
    await player.callMethod(
      iface,
      name,
      values,
      replySignature: DBusSignature(''),
    );
  }

  test('the desktop sees what plays and where it is', () async {
    expect(await desktop.listNames(), isNot(contains(MprisSession.busName)));
    await session.update(info());
    expect(await desktop.listNames(), contains(MprisSession.busName));
    final root = await player.getAllProperties('org.mpris.MediaPlayer2');
    expect(root['Identity'], const DBusString('Kinolune'));
    expect(root['DesktopEntry'], const DBusString('app.kinolune'));
    now = const Duration(seconds: 5);
    final p = await player.getAllProperties(iface);
    expect(p['PlaybackStatus'], const DBusString('Playing'));
    expect(p['Position'], const DBusInt64(65 * 1000 * 1000));
    final meta = p['Metadata']!.asStringVariantDict();
    expect(meta['xesam:title'], const DBusString('The Quiet Orbit'));
    expect(meta['mpris:length'], const DBusInt64(600 * 1000 * 1000));
    expect(
      meta['mpris:artUrl'],
      const DBusString('file:///tmp/a%20poster.jpg'),
    );
    expect(meta.containsKey('xesam:album'), isFalse);
    // A closed player is not in the widget.
    await session.clear();
    expect(await desktop.listNames(), isNot(contains(MprisSession.busName)));
    // And comes back with the next film.
    await session.update(info(id: 'm2'));
    expect(await desktop.listNames(), contains(MprisSession.busName));
  });

  test('DSN-078: an address of the app itself is not told', () async {
    Future<DBusValue?> art(String uri) async {
      await session.update(info()..['artworkUri'] = uri);
      return (await player.getProperty(
        iface,
        'Metadata',
      )).asStringVariantDict()['mpris:artUrl'];
    }

    expect(await art('http://127.0.0.1:4000/token/a.jpg'), isNull);
    expect(await art('http://localhost:4000/token/a.jpg'), isNull);
    expect(
      await art('file:///tmp/a.jpg'),
      const DBusString('file:///tmp/a.jpg'),
    );
    expect(
      await art('https://img.example/a.jpg'),
      const DBusString('https://img.example/a.jpg'),
    );
  });

  test('a film without a second line names nobody (BUG-281)', () async {
    Future<DBusValue?> artist() async => (await player.getProperty(
      iface,
      'Metadata',
    )).asStringVariantDict()['xesam:artist'];
    await session.update(info()..['subtitle'] = null);
    // Without the field GNOME writes «Unknown artist».
    expect(await artist(), DBusArray.string([]));
    await session.update(info());
    expect(await artist(), DBusArray.string(['Season 1']));
  });

  test('keys and buttons reach the player', () async {
    await session.update(info());
    await call('PlayPause');
    await session.update(info(playing: false));
    await call('PlayPause');
    await call('Next'); // nothing is next
    await session.update(info(playing: false, next: true));
    await call('Next');
    await call('Stop');
    await call('Seek', [const DBusInt64(-10 * 1000 * 1000)]);
    await call('Seek', [const DBusInt64(-600 * 1000 * 1000)]);
    final track = (await player.getProperty(
      iface,
      'Metadata',
    )).asStringVariantDict()['mpris:trackid']!;
    await call('SetPosition', [track, const DBusInt64(90 * 1000 * 1000)]);
    // For a film that is gone: not this one's business.
    await call('SetPosition', [
      DBusObjectPath('/app/kinolune/track/0'),
      const DBusInt64(1000),
    ]);
    expect(commands, [
      ('pause', null),
      ('play', null),
      ('next', null),
      ('stop', null),
      ('seek', 50000),
      ('seek', 0),
      ('seek', 90000),
    ]);
  });

  test('changes are announced once, a jump as a jump', () async {
    await session.update(info());
    final changed = <List<String>>[];
    final jumps = <int>[];
    final a = player.propertiesChanged.listen(
      (e) => changed.add(e.changedProperties.keys.toList()),
    );
    final b = DBusRemoteObjectSignalStream(
      object: player,
      interface: iface,
      name: 'Seeked',
    ).listen((e) => jumps.add(e.values[0].asInt64() ~/ 1000));
    await desktop.ping('org.freedesktop.DBus');
    now = const Duration(seconds: 10);
    await session.update(info(position: 70000)); // as expected
    await session.update(info(position: 70000, playing: false));
    await session.update(info(position: 300000, playing: false));
    await desktop.ping('org.freedesktop.DBus');
    await pumpEventQueue();
    expect(changed, [
      ['PlaybackStatus'],
    ]);
    expect(jumps, [300000]);
    await a.cancel();
    await b.cancel();
  });

  test('without a session bus nothing breaks', () async {
    var asked = 0;
    final lost = MprisSession(
      onCommand: (_, _) {},
      connect: () {
        asked++;
        return DBusClient(DBusAddress('unix:path=${dir.path}/nobody'));
      },
    );
    await lost.update(info());
    await lost.update(info(playing: false));
    await lost.clear();
    expect(asked, 1);
  }, timeout: const Timeout(Duration(seconds: 20)));
}
