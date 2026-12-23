// SPDX-License-Identifier: MPL-2.0
//
// UI-039: the «Загрузить с компьютера» page server on a real socket: the
// one-time code, the file going into the queue, the size limit, the name
// reduced to a plain name, too many wrong codes stopping it, and the
// screen that shows the address and stops the server when it closes.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/files/files_controller.dart' show UploadRequest;
import 'package:kinolune/files/web_upload.dart';
import 'package:kinolune/files/web_upload_screen.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart' show PersonalLibrary, PersonalLock;

/// One HTTP request over a raw socket: flutter_test replaces HttpClient
/// with one that answers 400 to everything.
Future<(int, String)> _raw(
  int port,
  String path, {
  String method = 'POST',
  List<int> body = const [],
}) async {
  final socket = await Socket.connect('127.0.0.1', port);
  socket.add(
    utf8.encode(
      '$method $path HTTP/1.1\r\nHost: 127.0.0.1\r\n'
      'Content-Length: ${body.length}\r\nConnection: close\r\n\r\n',
    ),
  );
  if (body.isNotEmpty) socket.add(body);
  await socket.flush();
  final bytes = <int>[];
  await for (final chunk in socket) {
    bytes.addAll(chunk);
  }
  socket.destroy();
  final text = utf8.decode(bytes, allowMalformed: true);
  final status = int.tryParse(text.split(' ').elementAtOrNull(1) ?? '') ?? 0;
  final i = text.indexOf('\r\n\r\n');
  return (status, i < 0 ? '' : text.substring(i + 4));
}

Future<(int, String)> _send(
  WebUploadServer s,
  String path, {
  String method = 'POST',
  List<int> body = const [],
}) => _raw(s.port!, path, method: method, body: body);

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('web_upload_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('the page and a file need the code; the file goes on', () async {
    final got = <(String, String)>[];
    final s = WebUploadServer(
      tempDir: tmp.path,
      onFile: (path, name) => got.add((path, name)),
      pageTitle: 'Kinolune — Личное',
      pageChoose: 'choose',
      pageHint: 'hint',
      pageSent: 'sent',
      pageFailed: 'failed',
    );
    await s.start(address: InternetAddress.loopbackIPv4);
    expect(s.code, hasLength(10));

    final (pageStatus, page) = await _send(s, s.path, method: 'GET');
    expect(pageStatus, 200);
    expect(page, contains('Kinolune — Личное'));
    expect(page, contains('choose'));
    expect(page, isNot(contains('{{')));
    expect(page, isNot(contains('http://'))); // nothing external

    final bytes = List<int>.generate(5000, (i) => i & 0xff);
    final (status, _) = await _send(
      s,
      '${s.path}/file?name=${Uri.encodeQueryComponent('../../Holiday 2026.mp4')}',
      body: bytes,
    );
    expect(status, 200);
    expect(got.single.$2, 'Holiday 2026.mp4');
    expect(File(got.single.$1).readAsBytesSync(), bytes);
    expect(File(got.single.$1).parent.path, tmp.path);

    expect((await _send(s, '/u/wrongcode0', method: 'GET')).$1, 404);
    expect((await _send(s, '/', method: 'GET')).$1, 404);
    await s.stop();
    expect(s.running, isFalse);
  });

  test('a file over the limit is refused and not kept', () async {
    final got = <String>[];
    final s = WebUploadServer(
      tempDir: tmp.path,
      onFile: (_, name) => got.add(name),
      maxBytes: 1000,
      pageTitle: 'Kinolune',
      pageChoose: 'choose',
      pageHint: 'hint',
      pageSent: 'sent',
      pageFailed: 'failed',
    );
    await s.start(address: InternetAddress.loopbackIPv4);
    final (status, _) = await _send(
      s,
      '${s.path}/file?name=big.mkv',
      body: List<int>.filled(2000, 1),
    );
    expect(status, 413);
    expect(got, isEmpty);
    expect(tmp.listSync(), isEmpty);
    await s.stop();
  });

  test('too many wrong codes stop the server', () async {
    final s = WebUploadServer(
      tempDir: tmp.path,
      onFile: (_, _) {},
      pageTitle: 'Kinolune',
      pageChoose: 'choose',
      pageHint: 'hint',
      pageSent: 'sent',
      pageFailed: 'failed',
    );
    await s.start(address: InternetAddress.loopbackIPv4);
    for (var i = 0; i < WebUploadServer.maxWrongCodes; i++) {
      await _send(s, '/u/guess$i', method: 'GET');
    }
    await s.stopped.timeout(const Duration(seconds: 5));
    expect(s.running, isFalse);
  });

  test('names become plain names', () {
    expect(safeUploadName('C:\\Users\\me\\clip.mp4'), 'clip.mp4');
    expect(safeUploadName('../../etc/passwd'), 'passwd');
    expect(safeUploadName('.hidden.mkv'), 'hidden.mkv');
    expect(safeUploadName('bad<>:"|?*name.mp4'), 'badname.mp4');
    expect(safeUploadName('   '), isNull);
    expect(safeUploadName('${'a' * 300}.mkv')!.length, 200);
    expect(safeUploadName('${'a' * 300}.mkv'), endsWith('.mkv'));
  });

  testWidgets('the screen shows the address and stops the page when closed', (
    t,
  ) async {
    const library = PersonalLibrary(
      id: 1,
      name: 'Личное',
      lock: PersonalLock.none,
      locked: false,
    );
    final handed = <UploadRequest>[];
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: kLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: WebUploadScreen(
          library: library,
          host: () async => '192.168.1.20',
          tempDir: () async => tmp.path,
          sink: (_, _, files) async => handed.addAll(files),
        ),
      ),
    );
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await t.pump();
    final url = t
        .widget<SelectableText>(find.byKey(const ValueKey('web-upload-url')))
        .data!;
    expect(url, startsWith('http://192.168.1.20:'));
    final uri = Uri.parse(url);
    expect(uri.path, startsWith('/u/'));
    // The file transfer itself is tested on the server above: a socket
    // from the test would wait on flutter_test's fake clock here.
    expect(handed, isEmpty);

    // Leaving the screen stops the page.
    await t.pumpWidget(const SizedBox());
    await t.pump();
    final closed = await t.runAsync(() async {
      try {
        final s = await Socket.connect(
          '127.0.0.1',
          uri.port,
          timeout: const Duration(seconds: 1),
        );
        s.destroy();
        return false;
      } catch (_) {
        return true;
      }
    });
    expect(closed, isTrue);
  });

  testWidgets('no home network: the screen says so', (t) async {
    const library = PersonalLibrary(
      id: 1,
      name: 'Личное',
      lock: PersonalLock.none,
      locked: false,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: kLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: WebUploadScreen(library: library, host: () async => null),
      ),
    );
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('web-upload-no-network')), findsOneWidget);
  });
}
