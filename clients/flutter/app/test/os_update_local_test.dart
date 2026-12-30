// SPDX-License-Identifier: MPL-2.0
//
// DIST-036: Kinolune OS updates on the device's own screen. The notice in
// the top right corner (shown for 3–5 s, then gone, a press opens the
// menu), the icon on Home, and the menu: «Обновить», what is new, size,
// the download, «Перезагрузить сейчас / Позже», going back, a refusal; on
// a computer and on a TV, in Russian, English and Ukrainian. The client of
// the agent's session socket is tested on a real unix socket.
//
// Screenshots:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/dist-036 \
//     flutter test test/os_update_local_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/os_update/local_os_update.dart';
import 'package:kinolune/os_update/os_update_controller.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

/// The agent as the menu sees it: an update waits; actions move it on.
class FakeOsAgent implements OsUpdateAgent {
  FakeOsAgent({this.refuse});

  ServerOsUpdate s = const ServerOsUpdate(
    state: ServerOsState.available,
    version: '0.1.0-alpha.1+45.20261201.1',
    availableVersion: '0.1.0-alpha.1+45.20261218.1',
    previousVersion: '0.1.0-alpha.0+45.20261120.1',
    window: '03:00-05:00',
    auto: 'download',
    notes: {
      'ru': 'Быстрее сканирование медиатеки. Исправлен звук по HDMI.',
      'en': 'Faster library scans. HDMI audio fixed.',
      'uk': 'Швидше сканування медіатеки. Виправлено звук через HDMI.',
    },
    downloadSize: 734003200,
  );
  final actions = <ServerOsAction>[];

  /// The refusal every action gets, when set.
  OsUpdateRefused? refuse;

  @override
  Future<ServerOsUpdate> status() async => s;

  ServerOsUpdate _with(ServerOsState state, {bool later = false}) =>
      ServerOsUpdate(
        state: state,
        version: s.version,
        availableVersion: s.availableVersion,
        previousVersion: s.previousVersion,
        window: s.window,
        notes: s.notes,
        downloadSize: s.downloadSize,
        installLater: later,
      );

  @override
  Future<void> act(ServerOsAction action) async {
    actions.add(action);
    if (refuse case final r?) throw r;
    s = switch (action) {
      ServerOsAction.download => _with(ServerOsState.downloaded),
      ServerOsAction.installLater => _with(
        ServerOsState.downloaded,
        later: true,
      ),
      ServerOsAction.cancel => _with(ServerOsState.downloaded),
      _ => s,
    };
  }
}

Future<OsUpdateController> _pump(
  WidgetTester tester,
  FakeOsAgent agent, {
  FormFactor formFactor = FormFactor.desktop,
  Size size = const Size(1440, 900),
  String lang = 'ru',
}) async {
  setSurface(tester, size);
  final c = OsUpdateController(
    agent,
    firstLook: Duration.zero,
    every: const Duration(hours: 1),
    fast: const Duration(hours: 1),
  );
  final services = await demoServices(osUpdates: c);
  services.locale.value = Locale(lang);
  await tester.pumpWidget(testApp(services, formFactor: formFactor));
  await c.refresh();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return c;
}

Future<void> _done(WidgetTester tester, OsUpdateController c) async {
  await tester.pumpWidget(const SizedBox());
  c.dispose();
  await settle(tester, 4);
}

void main() {
  setUpAll(loadAppFonts);

  test('BUG-428: the version for people, the build only to tell two apart', () {
    ServerOsUpdate os(String now, String next, [String? before]) =>
        ServerOsUpdate(
          state: ServerOsState.available,
          version: now,
          availableVersion: next,
          previousVersion: before,
        );
    var s = os('0.1.0+45.20261201.1', '0.2.0+45.20261218.2', '0.1.0+45.1.1');
    expect((s.versionName, s.availableName), ('0.1.0', '0.2.0'));
    expect(s.previousName, '0.1.0 (45.1.1)');
    // From an image that had only the build, and one more without any.
    s = os('45.20261201.1', '0.1.0+45.20261218.2');
    expect((s.versionName, s.availableName), ('45.20261201.1', '0.1.0'));
    expect(s.previousName, isNull);
  });

  testWidgets('desktop: notice for 4 s, the menu, update, later, restart', (
    tester,
  ) async {
    final agent = FakeOsAgent();
    final c = await _pump(tester, agent);
    final notice = _key('os-update-notice-0.1.0-alpha.1+45.20261218.1');
    expect(notice, findsOneWidget);
    expect(
      find.text(
        'Доступно обновление Kinolune OS 0.1.0-alpha.1 (45.20261218.1)',
      ),
      findsWidgets,
    );
    expect(_key('os-update-icon'), findsOneWidget);
    await capture(tester, 'desktop-notice-ru');

    // Gone after 3–5 s; a second look at the same version says nothing.
    await tester.pump(const Duration(seconds: 3));
    expect(notice, findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 600));
    expect(notice, findsNothing);
    await c.refresh();
    await tester.pump();
    expect(notice, findsNothing);
    // The icon stays while the update waits.
    expect(_key('os-update-icon'), findsOneWidget);

    await tester.tap(_key('os-update-icon'));
    await settle(tester);
    expect(_key('os-update-menu'), findsOneWidget);
    expect(find.text('Сейчас установлена 0.1.0-alpha.1'), findsOneWidget);
    expect(find.textContaining('734'), findsOneWidget);
    expect(
      find.text('Быстрее сканирование медиатеки. Исправлен звук по HDMI.'),
      findsOneWidget,
    );
    expect(_key('os-update-do'), findsOneWidget);
    await capture(tester, 'desktop-menu-ru');

    await tester.tap(_key('os-update-do'));
    await settle(tester);
    expect(agent.actions, [ServerOsAction.download]);
    expect(
      find.text('Обновление 0.1.0-alpha.1 (45.20261218.1) скачано'),
      findsOneWidget,
    );
    expect(_key('os-update-reboot'), findsOneWidget);
    await capture(tester, 'desktop-ready-ru');

    await tester.tap(_key('os-update-later'));
    await settle(tester);
    expect(agent.actions.last, ServerOsAction.installLater);
    expect(
      find.text(
        'Обновление 0.1.0-alpha.1 (45.20261218.1) установится с 03:00 до 05:00',
      ),
      findsOneWidget,
    );
    expect(_key('os-update-cancel'), findsOneWidget);

    await tester.tap(_key('os-update-reboot'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(agent.actions.last, ServerOsAction.install);
    expect(c.restarting, isTrue);
    expect(find.text('Перезагружаемся…'), findsOneWidget);
    await _done(tester, c);
  });

  testWidgets('desktop: the notice opens the menu; going back', (tester) async {
    final agent = FakeOsAgent();
    final c = await _pump(tester, agent, lang: 'en');
    await tester.tap(_key('os-update-notice-0.1.0-alpha.1+45.20261218.1'));
    await settle(tester);
    expect(_key('os-update-menu'), findsOneWidget);
    expect(
      find.text('Faster library scans. HDMI audio fixed.'),
      findsOneWidget,
    );
    expect(find.text('Update'), findsWidgets);
    await capture(tester, 'desktop-menu-en');

    await tester.tap(_key('os-update-rollback'));
    await settle(tester);
    await tester.tap(_key('os-update-rollback-confirm'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(agent.actions, [ServerOsAction.rollback]);
    expect(c.restarting, isTrue);
    await _done(tester, c);
  });

  testWidgets('desktop: a refusal is said in words', (tester) async {
    final agent = FakeOsAgent(
      refuse: const OsUpdateRefused(403, 'forbidden', 'only the active…'),
    );
    final c = await _pump(tester, agent, lang: 'uk');
    await tester.tap(_key('os-update-icon'));
    await settle(tester);
    expect(find.text('Що нового'), findsOneWidget);
    await tester.tap(_key('os-update-do'));
    await settle(tester);
    expect(
      find.text('Оновлювати систему можна лише з екрана самого пристрою.'),
      findsOneWidget,
    );
    await capture(tester, 'desktop-forbidden-uk');
    await _done(tester, c);
  });

  testWidgets('desktop: a replaced version is told in the language', (
    tester,
  ) async {
    // The agent answers in English and adds a code (BUG-380).
    Map<String, dynamic> failed(String code) => {
      'update': {
        'state': 'available',
        'available': {'version': '45.3'},
        'last_error': {
          'op': 'apply',
          'message': 'the chosen version…',
          if (code.isNotEmpty) ...{'code': code, 'version': '45.3'},
        },
      },
    };
    for (final (code, text) in [
      ('version-replaced', 'Замість вибраної версії вийшла 45.3.'),
      ('version-withdrawn', 'Версію 45.3 більше не роздають.'),
      ('', 'Остання спроба не вдалася: the chosen version…'),
      ('new-code', 'Остання спроба не вдалася: the chosen version…'),
    ]) {
      final agent = FakeOsAgent()..s = parseAgentStatus(failed(code));
      final c = await _pump(tester, agent, lang: 'uk');
      await tester.tap(_key('os-update-icon'));
      await settle(tester);
      expect(find.textContaining(text), findsOneWidget, reason: code);
      await _done(tester, c);
    }
  });

  testWidgets('tv: the notice takes no focus; the icon opens the menu', (
    tester,
  ) async {
    final agent = FakeOsAgent();
    final c = await _pump(
      tester,
      agent,
      formFactor: FormFactor.tv,
      size: const Size(1920, 1080),
    );
    expect(
      _key('os-update-notice-0.1.0-alpha.1+45.20261218.1'),
      findsOneWidget,
    );
    await capture(tester, 'tv-notice-ru');
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 600));
    // A remote reaches the icon with the arrows and opens the menu.
    bool focusedIn(String key) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return false;
      var found = false;
      ctx.visitAncestorElements((e) {
        if (e.widget.key == ValueKey(key)) found = true;
        return !found;
      });
      return found;
    }

    for (var i = 0; i < 14 && !focusedIn('os-update-icon'); i++) {
      await pressKey(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focusedIn('os-update-icon'), isTrue);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(_key('os-update-menu'), findsOneWidget);
    expect(find.byType(Dialog), findsOneWidget);
    await capture(tester, 'tv-menu-ru');
    // «Обновить» has the focus: OK starts the download.
    expect(focusedIn('os-update-do'), isTrue);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(agent.actions, [ServerOsAction.download]);
    await _done(tester, c);
  });

  testWidgets('nothing without an update agent', (tester) async {
    setSurface(tester, const Size(1440, 900));
    final services = await demoServices();
    await tester.pumpWidget(testApp(services));
    await settle(tester);
    expect(_key('os-update-icon'), findsNothing);
  });

  test('the session socket client speaks HTTP to the agent', () async {
    if (!Platform.isLinux && !Platform.isMacOS) return;
    final dir = await Directory.systemTemp.createTemp('osu');
    final path = '${dir.path}/s.sock';
    final server = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    final requests = <String>[];
    server.listen((sock) async {
      final buf = <int>[];
      await for (final chunk in sock) {
        buf.addAll(chunk);
        final text = utf8.decode(buf, allowMalformed: true);
        final head = text.indexOf('\r\n\r\n');
        if (head < 0) continue;
        final len = int.parse(
          RegExp(r'Content-Length: (\d+)').firstMatch(text)!.group(1)!,
        );
        if (buf.length < head + 4 + len) continue;
        requests.add(text);
        final String body;
        final String status;
        if (text.startsWith('GET /v1/status')) {
          status = '200 OK';
          body = jsonEncode({
            'os_version': '45.1',
            'rollback': {'version': '45.0'},
            'update': {
              'state': 'available',
              'current_version': '45.1',
              'available': {'version': '45.2'},
              'pending_apply': false,
              'operation': null,
              'rollout': {
                'allowed': true,
                'notes': {'ru': 'Новое', 'en': 'New'},
                'size': 1000,
              },
            },
            'settings': {
              'channel': 'stable',
              'auto': 'install',
              'window': '03:00-05:00',
            },
          });
        } else if (text.startsWith('POST /v1/rollback')) {
          status = '403 Forbidden';
          body = '{"error":"no","code":"forbidden"}';
        } else {
          status = '202 Accepted';
          body = '{"operation":{"kind":"download"}}';
        }
        sock.add(
          utf8.encode(
            'HTTP/1.0 $status\r\nContent-Type: application/json\r\n\r\n$body',
          ),
        );
        await sock.close();
        break;
      }
    });
    final agent = LocalOsUpdateAgent(socket: path);
    final s = await agent.status();
    expect(s.state, ServerOsState.available);
    expect(s.version, '45.1');
    expect(s.availableVersion, '45.2');
    expect(s.previousVersion, '45.0');
    expect(s.notes, {'ru': 'Новое', 'en': 'New'});
    expect(s.downloadSize, 1000);
    expect(s.auto, 'install');

    await agent.act(ServerOsAction.installLater);
    expect(requests.last, startsWith('POST /v1/update/apply HTTP/1.0'));
    expect(requests.last, endsWith('{"when":"maintenance"}'));
    await expectLater(
      agent.act(ServerOsAction.rollback),
      throwsA(
        isA<OsUpdateRefused>()
            .having((e) => e.status, 'status', 403)
            .having((e) => e.code, 'code', 'forbidden'),
      ),
    );
    await server.close();
    await dir.delete(recursive: true);
  });
}
