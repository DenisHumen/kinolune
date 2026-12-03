// SPDX-License-Identifier: MPL-2.0
//
// SUB-005: every notification of the app goes through one `Notifier`. A
// recording implementation gets each kind; the local one puts banners into
// the UI-026 queue and system notifications into the platform notifier; no
// code but the local implementation posts to the queue directly.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/live_notifications.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

/// Records every notification and hands it on to the local
/// implementation, so the app behaves as usual.
class _Recorder implements Notifier {
  Notifier? local;
  final banners = <InAppNotice>[];
  final system = <SystemNotice>[];

  Set<InAppNoticeKind> get kinds => {
    ...banners.map((n) => n.kind),
    ...system.map((n) => n.kind),
  };

  @override
  bool post(InAppNotice notice) {
    banners.add(notice);
    return local?.post(notice) ?? true;
  }

  @override
  Future<void> show(SystemNotice notice) async {
    system.add(notice);
    await local?.show(notice);
  }
}

class _Platform implements LiveNotifier {
  final shown = <(String, String, String?)>[];

  @override
  Future<bool> init() async => true;

  @override
  Future<void> show(
    LiveAlertInfo alert, {
    required String title,
    String? body,
  }) async => shown.add((alert.streamId, title, body));
}

InAppNotice _n(String id, InAppNoticeKind kind, {String? itemId}) =>
    InAppNotice(id: id, kind: kind, title: (_) => id, itemId: itemId);

LiveAlertInfo _alert(String streamId) => LiveAlertInfo(
  userId: '7002',
  login: 'lunaforge',
  displayName: 'LunaForge',
  streamId: streamId,
  startedAt: DateTime(2026, 12, 3, 20),
  detectedAt: DateTime(2026, 12, 3, 20, 1),
  source: 'recording',
);

void main() {
  setUpAll(loadAppFonts);

  group('local implementation', () {
    test('every kind reaches the banner queue', () {
      final queue = InAppNotices(maxQueued: InAppNoticeKind.values.length);
      final rec = _Recorder()..local = LocalNotifier.banners(queue);
      for (final kind in InAppNoticeKind.values) {
        expect(rec.post(_n(kind.name, kind)), isTrue);
      }
      expect(rec.kinds, InAppNoticeKind.values.toSet());
      expect([
        ?queue.current,
        ...queue.queued,
      ].map((n) => n.kind), InAppNoticeKind.values);
    });

    test('the queue filter still refuses (UI-025)', () {
      final queue = InAppNotices()..filter = (n) => n.itemId != 'secret';
      final n = LocalNotifier.banners(queue);
      expect(n.post(_n('a', InAppNoticeKind.library, itemId: 'secret')), false);
      expect(queue.current, isNull);
    });

    test('system notifications go to the platform notifier', () async {
      final platform = _Platform();
      final n = LocalNotifier(banners: InAppNotices(), system: () => platform);
      await n.show(
        SystemNotice(
          kind: InAppNoticeKind.download,
          target: _alert('recording-7'),
          title: 'Ready',
          body: 'In Recordings',
        ),
      );
      expect(platform.shown, [('recording-7', 'Ready', 'In Recordings')]);
      // Without a platform notifier nothing is shown and nothing fails.
      await LocalNotifier.banners(InAppNotices()).show(
        SystemNotice(
          kind: InAppNoticeKind.live,
          target: _alert('1'),
          title: 'Live',
        ),
      );
    });
  });

  group('through the app', () {
    testWidgets('the feeds deliver through the app notifier', (t) async {
      setSurface(t, const Size(1280, 800));
      final rec = _Recorder();
      final sync = FakeDeviceSync.demo();
      final s = await demoServices(empty: true, sync: sync, notifier: rec);
      rec.local = LocalNotifier(banners: s.notices);
      expect(s.notifier, same(rec));
      await s.completeOnboarding();
      await t.pumpWidget(testApp(s));
      await settle(t);

      // A scan adds titles: the library kind.
      await s.library.addSource(
        const MediaSource(
          id: 'src-new',
          kind: SourceKind.localFolder,
          name: 'Films',
          path: '/media',
        ),
      );
      await t.runAsync(() => s.library.scan(sourceId: 'src-new').drain<void>());
      await settle(t, 6);
      expect(rec.kinds, contains(InAppNoticeKind.library));

      // Another device starts a title: the handoff kind.
      final movie = (await s.library.movies().first).first;
      final tv = sync.devices().firstWhere((d) => d.kind == SyncDeviceKind.tv);
      sync.receiveTakeover(deviceId: tv.id, itemId: movie.id);
      await settle(t, 4);
      expect(rec.kinds, contains(InAppNoticeKind.handoff));

      // And the local implementation put them on screen.
      expect(find.byKey(const ValueKey('in-app-notice')), findsOneWidget);
      expect(
        [?s.notices.current, ...s.notices.queued].map((n) => n.id),
        containsAll(rec.banners.map((n) => n.id).toSet()),
      );
      expect(find.text(en.noticeNewInLibrary), findsOneWidget);
    });

    testWidgets('the app notifier defaults to the local one', (t) async {
      final s = await demoServices();
      expect(s.notifier, isA<LocalNotifier>());
      expect(s.notifier.post(_n('x', InAppNoticeKind.update)), isTrue);
      expect(s.notices.current?.id, 'x');
    });
  });

  test('nothing but the local implementation posts to the queue', () {
    // Banners go through Notifier.post; InAppNotices.post is the queue's
    // own method, called only by LocalNotifier.
    final direct = RegExp(r'\bnotices\??\.post\(|\bbanners\.post\(');
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.path.endsWith('notices${Platform.pathSeparator}notifier.dart')) {
        continue;
      }
      final text = f.readAsStringSync();
      if (direct.hasMatch(text)) offenders.add(f.path);
    }
    expect(offenders, isEmpty, reason: 'post through Notifier (SUB-005)');
  });

  test('every kind has a source in the app', () {
    // The kinds the feeds and controllers post; a new kind needs a sender
    // that goes through Notifier, and a row here.
    final sources = <InAppNoticeKind, String>{
      InAppNoticeKind.library: 'lib/notices/notice_feeds.dart',
      InAppNoticeKind.handoff: 'lib/notices/notice_feeds.dart',
      InAppNoticeKind.download: 'lib/notices/notice_feeds.dart',
      InAppNoticeKind.live: 'lib/notices/notice_feeds.dart',
      InAppNoticeKind.remoteInput: 'lib/sync/remote_input.dart',
      InAppNoticeKind.availability: 'lib/notices/availability_notices.dart',
      // PKG-022 shows updates in its own strip; the kind stays for it.
      InAppNoticeKind.update: 'lib/notices/notice_host.dart',
    };
    expect(sources.keys.toSet(), InAppNoticeKind.values.toSet());
    for (final MapEntry(:key, :value) in sources.entries) {
      expect(
        File(value).readAsStringSync(),
        contains('InAppNoticeKind.${key.name}'),
        reason: value,
      );
    }
  });
}
