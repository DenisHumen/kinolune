// SPDX-License-Identifier: MPL-2.0
//
// SRV-023: «Найден новый сервер — нажмите, чтобы настроить» without the
// widgets — the setup link, the list of shown servers (shared with the
// desktop agent and the Android check), one LAN check, a push that finds
// nothing on the LAN, and the Linux autostart entry of the agent.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/notice_agent.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/server_notice.dart';

const _fresh = DiscoveredServer(
  name: 'Дача',
  host: '192.168.1.50',
  port: 8487,
  id: 'new-1',
  fingerprint: 'sha256:ab',
  needsSetup: true,
);

const _setUp = DiscoveredServer(
  name: 'Дом',
  host: '192.168.1.9',
  port: 8487,
  id: 'old-1',
);

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('srv023'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('the setup link carries only the server id', () {
    final link = serverSetupLink('new-1');
    expect(link, 'kinolune://setup?server=new-1');
    expect(serverIdOfSetupLink(link), 'new-1');
    expect(AppLink.parse(link), isA<NewServerLink>());
    expect((AppLink.parse(link)! as NewServerLink).id, 'new-1');
    // The device-setup QR of the sync family is not a server link.
    expect(serverIdOfSetupLink('kinolune://setup?v=1&c=123456&n=TV'), isNull);
    expect(AppLink.parse('kinolune://setup?v=1&c=123456&n=TV'), isNull);
    // No addresses or paths.
    expect(
      serverIdOfSetupLink('kinolune://setup?server=10.0.0.1:8487'),
      isNull,
    );
    expect(serverIdOfSetupLink('kinolune://setup?server=${'a' * 65}'), isNull);
    expect(serverIdOfSetupLink('https://setup?server=new-1'), isNull);
  });

  test('SRV-026: the QR code of the web page adds an address at home, '
      'never one of the internet', () {
    String link(String address) => Uri(
      scheme: 'kinolune',
      host: 'setup',
      queryParameters: {'server': 'old-1', 'address': address},
    ).toString();
    for (final home in [
      '192.168.1.10:8487',
      '10.0.0.2:9000',
      '172.16.4.4:8487',
    ]) {
      final parsed = AppLink.parse(link(home));
      expect(parsed, isA<NewServerLink>());
      expect((parsed! as NewServerLink).address, home);
    }
    for (final bad in [
      '8.8.8.8:8487',
      '172.32.0.1:8487',
      '127.0.0.1:8487',
      'evil.example:8487',
      'user@192.168.1.10:8487',
      '192.168.1.10:8487/path',
      '192.168.1.10:8487?x=1',
      '',
    ]) {
      expect(serverAddressOfSetupLink(link(bad)), isNull, reason: bad);
    }
  });

  test('shown servers: one notice per server, again after 30 days, the '
      "agent's file is read", () async {
    var now = DateTime.utc(2026, 12, 2);
    final seen = ServerNoticeSeen(
      File('${dir.path}/$kServerNoticesFile'),
      clock: () => now,
    );
    expect(await seen.isSeen('new-1'), isFalse);
    await seen.mark('new-1');
    expect(await seen.isSeen('new-1'), isTrue);
    now = now.add(const Duration(days: 31));
    expect(await seen.isSeen('new-1'), isFalse);

    // As the desktop agent (serde) writes it.
    final at = DateTime.utc(2026, 12, 2).millisecondsSinceEpoch ~/ 1000;
    File('${dir.path}/$kServerNoticesFile')
        .writeAsStringSync('{"v":1,"seen":{"from-agent":$at}}');
    now = DateTime.utc(2026, 12, 3);
    expect(await seen.isSeen('from-agent'), isTrue);
    await seen.mark('x');
    final data = jsonDecode(
      File('${dir.path}/$kServerNoticesFile').readAsStringSync(),
    ) as Map;
    expect(data['v'], 1);
    expect((data['seen'] as Map).keys, containsAll(['from-agent', 'x']));
  });

  test('a LAN check shows each new server once', () async {
    final seen = ServerNoticeSeen.inDir(dir.path);
    const lan = StaticSourceDiscovery([], servers: [_fresh, _setUp]);
    final shown = <String>[];
    Future<bool> show(DiscoveredServer s) async {
      shown.add(s.id!);
      return true;
    }

    expect(
      await runServerNoticeCheck(
        discovery: lan,
        seen: seen,
        show: show,
        window: const Duration(milliseconds: 50),
      ),
      1,
    );
    expect(shown, ['new-1']);
    // The next check (15 minutes later) is quiet.
    expect(
      await runServerNoticeCheck(
        discovery: lan,
        seen: seen,
        show: show,
        window: const Duration(milliseconds: 50),
      ),
      0,
    );
  });

  test('a push «new server» shows nothing when no new server is on this '
      'LAN (CGNAT neighbours), and a notice when there is one', () async {
    final shown = <String>[];
    Future<bool> show(DiscoveredServer s) async {
      shown.add(s.id!);
      return true;
    }

    const push = {'kind': kPushNewServer};
    expect(
      await handleServerPush(
        push,
        discovery: const StaticSourceDiscovery([], servers: [_setUp]),
        seen: ServerNoticeSeen.inDir(dir.path),
        show: show,
        window: const Duration(milliseconds: 50),
      ),
      0,
    );
    expect(shown, isEmpty);
    expect(
      await handleServerPush(
        {'kind': 'other'},
        discovery: const StaticSourceDiscovery([], servers: [_fresh]),
        seen: ServerNoticeSeen.inDir(dir.path),
        show: show,
        window: const Duration(milliseconds: 50),
      ),
      0,
    );
    expect(
      await handleServerPush(
        push,
        discovery: const StaticSourceDiscovery([], servers: [_fresh]),
        seen: ServerNoticeSeen.inDir(dir.path),
        show: show,
        window: const Duration(milliseconds: 50),
      ),
      1,
    );
    expect(shown, ['new-1']);
  });

  test('the server of a link is looked up on the LAN', () async {
    const lan = StaticSourceDiscovery([], servers: [_fresh, _setUp]);
    expect((await findNewServerOnLan(lan, 'new-1'))?.fingerprint, 'sha256:ab');
    // Set up: no longer offered.
    expect(
      await findNewServerOnLan(
        lan,
        'old-1',
        timeout: const Duration(milliseconds: 50),
      ),
      isNull,
    );
    expect(
      await findNewServerOnLan(
        const NoSourceDiscovery(),
        'new-1',
        timeout: const Duration(milliseconds: 50),
      ),
      isNull,
    );
  });

  test('Linux: the agent starts at login and now, and goes when switched '
      'off', () async {
    final started = <List<String>>[];
    final agent = LinuxNoticeAgent(
      executable: '/opt/My Apps/kinolune',
      dataDir: '/home/u/.local/share/app.kinolune',
      autostartDir: '${dir.path}/autostart',
      start: (exe, args) async => started.add([exe, ...args]),
    );
    final prefs = MemoryPreferences();
    final notices = ServerNotices(
      seen: ServerNoticeSeen.inDir(dir.path),
      preferences: prefs,
      background: agent,
    );
    expect(notices.backgroundSupported, isTrue);
    // On by default.
    await notices.start();
    final entry = agent.autostartFile.readAsStringSync();
    expect(
      entry,
      contains(
        'Exec="/opt/My Apps/kinolune" --notice-agent --data-dir '
        '/home/u/.local/share/app.kinolune\n',
      ),
    );
    expect(entry, contains('NoDisplay=true'));
    expect(started.single, [
      '/opt/My Apps/kinolune',
      '--notice-agent',
      '--data-dir',
      '/home/u/.local/share/app.kinolune',
    ]);

    await notices.setEnabled(false);
    expect(agent.autostartFile.existsSync(), isFalse);
    // The agent reads this key from preferences.json and quits.
    expect(await prefs.read(Preferences.serverNoticeAgent), 'false');
    await notices.start();
    expect(agent.autostartFile.existsSync(), isFalse);
    expect(started, hasLength(1));
  });

  test(
    'BUG-435: notifications are asked for once, not during the setup',
    () async {
      final prefs = MemoryPreferences();
      var asked = 0;
      ServerNotices notices() => ServerNotices(
        seen: ServerNoticeSeen.inDir(dir.path),
        preferences: prefs,
        background: _Background(),
        askPermission: () async => asked++,
      );
      // The first start shows the setup.
      await notices().start();
      expect(asked, 0);
      await prefs.write(Preferences.onboardingDone, 'true');
      await notices().start();
      await notices().start();
      expect(asked, 1);
    },
  );

  test('Exec quoting of the autostart entry', () {
    final agent = LinuxNoticeAgent(
      executable: r'/x/a"b$c\d',
      dataDir: '/d/100%',
      autostartDir: '/tmp',
    );
    expect(
      agent.desktopEntry,
      contains(
        r'Exec="/x/a\\"b\\$c\\\\d" --notice-agent --data-dir "/d/100%%"',
      ),
    );
  });
}

class _Background implements NoticeBackground {
  @override
  bool get supported => true;

  @override
  Future<void> apply({required bool on}) async {}
}
