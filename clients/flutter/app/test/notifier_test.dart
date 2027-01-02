// SPDX-License-Identifier: MPL-2.0
//
// SUB-005: every notification of the app goes through one `Notifier`. A
// recording implementation gets each kind; the local one puts banners into
// the UI-026 queue and system notifications into the platform notifier; no
// code but the local implementation posts to the queue directly, and none
// calls the platform notifiers ("X is live", remote input) around it.

import 'dart:async';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show InterruptionLevel;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/sync/remote_input.dart';
import 'package:kinolune/twitch/live_notifications.dart';
import 'package:kinolune/twitch/live_notifications_platform.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

/// Records every notification and hands it on to the local
/// implementation, so the app behaves as usual.
class _Recorder implements Notifier {
  Notifier? local;
  final banners = <InAppNotice>[];
  final system = <SystemNotice>[];
  final cancelled = <InAppNoticeKind>[];
  final prepared = <InAppNoticeKind>[];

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

  @override
  Future<void> cancel(InAppNoticeKind kind) async {
    cancelled.add(kind);
    await local?.cancel(kind);
  }

  @override
  Future<bool> prepare(InAppNoticeKind kind) async {
    prepared.add(kind);
    return await local?.prepare(kind) ?? true;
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

class _RichPlatform extends _Platform implements RichLiveNotifier {
  final notices = <LiveNotice>[];

  @override
  Future<void> showNotice(LiveNotice notice) async => notices.add(notice);
}

class _TitlePlatform extends _Platform implements TitleNotifier {
  bool allowed = true;
  final titles = <TitleNotice>[];

  @override
  Future<bool> mayShow() async => allowed;

  @override
  Future<void> showTitle(TitleNotice notice) async => titles.add(notice);
}

class _InputPlatform implements RemoteInputNotifier {
  final shown = <String>[];
  int cancels = 0;
  int asks = 0;

  @override
  Future<void> ensurePermission() async => asks++;

  @override
  Future<void> show({required String title, required String body}) async =>
      shown.add('$title | $body');

  @override
  Future<void> cancel() async => cancels++;
}

class _Source implements LiveEventSource {
  final events = StreamController<LiveEvent>.broadcast();

  @override
  Stream<LiveEvent> start(List<LiveWatch> channels, LivePower power) =>
      events.stream;

  @override
  void update(List<LiveWatch> channels) {}

  @override
  void setPower(LivePower power) {}

  @override
  void pollNow() {}

  @override
  void stop() {}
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
      expect(
        [?queue.current, ...queue.queued].map((n) => n.kind),
        InAppNoticeKind.values,
      );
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

    test('"X is live": the whole notice to a rich platform', () async {
      final rich = _RichPlatform();
      final notice = liveNoticeOf(en, [_alert('9')], now: DateTime(2026, 12));
      final n = LocalNotifier(banners: InAppNotices(), system: () => rich);
      expect(await n.prepare(InAppNoticeKind.live), isTrue);
      await n.show(
        SystemNotice(
          kind: InAppNoticeKind.live,
          target: notice.alerts.first,
          title: 'plain',
          live: notice,
        ),
      );
      expect(rich.notices, [notice]);
      expect(rich.shown, isEmpty);
      // A plain platform gets the title and body.
      final plain = _Platform();
      await LocalNotifier(banners: InAppNotices(), system: () => plain).show(
        SystemNotice(kind: InAppNoticeKind.live, title: 'plain', live: notice),
      );
      expect(plain.shown, [('9', 'plain', null)]);
    });

    test('remote input goes to its own platform notifier', () async {
      final input = _InputPlatform();
      final live = _Platform();
      final n = LocalNotifier(
        banners: InAppNotices(),
        system: () => live,
        remoteInput: () => input,
      );
      expect(await n.prepare(InAppNoticeKind.remoteInput), isTrue);
      await n.show(
        const SystemNotice(
          kind: InAppNoticeKind.remoteInput,
          title: 'Type',
          body: 'TV',
        ),
      );
      await n.cancel(InAppNoticeKind.remoteInput);
      expect(input.shown, ['Type | TV']);
      expect((input.asks, input.cancels), (1, 1));
      expect(live.shown, isEmpty);
      // Without one: nothing shown, no permission.
      expect(
        await LocalNotifier.banners(InAppNotices())
            .prepare(InAppNoticeKind.remoteInput),
        isFalse,
      );
    });
  });

  group('notices about titles (EXT-003)', () {
    const notice = TitleNotice(
      id: 7,
      title: 'Harbor Lights',
      payload: 'kinolune://item/m1?s=a',
      buttons: TitleButtons.tvAndLater,
    );
    const system = SystemNotice(
      kind: InAppNoticeKind.download,
      title: 'Harbor Lights',
      item: notice,
    );

    test('only a platform that knows them, and only when allowed', () async {
      final ios = _TitlePlatform();
      final n = LocalNotifier(banners: InAppNotices(), system: () => ios);
      await n.show(system);
      expect(ios.titles, [notice]);
      ios.allowed = false;
      await n.show(system);
      expect(ios.titles, hasLength(1));
      final other = _Platform();
      await LocalNotifier(
        banners: InAppNotices(),
        system: () => other,
      ).show(system);
      expect(other.shown, isEmpty);
    });

    test('buttons: in order, none opens the app', () {
      final all = {for (final c in noticeCategories(en)) c.identifier: c};
      expect(
        {
          for (final c in all.values)
            c.identifier: [for (final a in c.actions) a.identifier],
        },
        {
          kTitleTvCategory: [kNoticeActionTv, kNoticeActionLater],
          kTitleCategory: [kNoticeActionLater],
          kLiveCategory: [kLiveActionMute],
        },
      );
      for (final c in all.values) {
        for (final a in c.actions) {
          expect(a.options, isEmpty, reason: a.identifier);
        }
      }
    });

    test('details: the category carries the buttons', () {
      String? category(TitleButtons b) => titleNotificationDetails(
        TitleNotice(id: 1, title: 'x', payload: 'y', buttons: b),
      ).iOS!.categoryIdentifier;
      expect(category(TitleButtons.none), isNull);
      expect(category(TitleButtons.later), kTitleCategory);
      expect(category(TitleButtons.tvAndLater), kTitleTvCategory);
      final quiet = titleNotificationDetails(
        const TitleNotice(id: 1, title: 'x', payload: 'y', quiet: true),
      ).iOS!;
      expect(quiet.presentSound, isFalse);
      expect(quiet.interruptionLevel, InterruptionLevel.passive);
    });
  });

  group('system notices of the controllers', () {
    test('"X is live" of TWI-009 goes through the Notifier', () async {
      final backend = FakeTwitchBackend.demo(now: demoNow);
      final prefs = MemoryPreferences();
      final twitch = TwitchService(
        backend: backend,
        preferences: prefs,
        clock: () => demoNow,
      );
      await twitch.init();
      final source = _Source();
      final platform = _Platform();
      final rec = _Recorder();
      final live = LiveNotificationController(
        twitch: twitch,
        preferences: prefs,
        notifier: platform,
        appNotifier: () => rec,
        sourceFor: () => source,
        texts: (a) => liveTexts(en, a),
        l10n: () => en,
      );
      await live.init();
      final c = backend.channels.first;
      await twitch.addFavorite(c);
      await pumpEventQueue();
      expect(live.running, isTrue);
      expect(rec.prepared, [InAppNoticeKind.live]);

      source.events.add(
        LiveEvent.alert(
          LiveAlertInfo(
            userId: c.userId!,
            login: c.login,
            displayName: c.displayName,
            streamId: 's-1',
            startedAt: demoNow,
            detectedAt: demoNow,
            source: 'polling',
          ),
        ),
      );
      await pumpEventQueue();
      expect(rec.system.map((n) => n.kind), [InAppNoticeKind.live]);
      expect(rec.system.single.live?.alerts.single.streamId, 's-1');
      expect(platform.shown, isEmpty, reason: 'only through the Notifier');
      live.dispose();
    });

    test('the phone\'s "type on the TV" goes through the Notifier', () async {
      final sync = FakeDeviceSync.demo();
      final rec = _Recorder();
      final phone = PhoneRemoteInput(sync: sync, notifier: rec, l10n: () => en)
        ..start();
      phone.foreground = false;
      sync.receiveInput(
        const RemoteInputFrame(
          session: 'tv-1',
          action: RemoteInputAction.request,
          deviceId: 'tv',
          deviceName: 'TV',
          field: RemoteInputField.text,
        ),
      );
      await pumpEventQueue();
      expect(rec.system.map((n) => n.kind), [InAppNoticeKind.remoteInput]);
      phone.foreground = true;
      expect(rec.cancelled, [InAppNoticeKind.remoteInput]);
      await phone.opened();
      expect(rec.prepared, [InAppNoticeKind.remoteInput]);
      phone.dispose();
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
      expect(find.textContaining(en.noticeNewInLibrary), findsOneWidget);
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
      // BUG-687: the action of a message of this window waits in the quick
      // menu of a TV. It is not news for other devices or the system.
      if (f.path.endsWith('widgets${Platform.pathSeparator}k_message.dart')) {
        continue;
      }
      final text = f.readAsStringSync();
      if (direct.hasMatch(text)) offenders.add(f.path);
    }
    expect(offenders, isEmpty, reason: 'post through Notifier (SUB-005)');
  });

  test('the platform notifiers are called only by LocalNotifier', () {
    // The controllers hand their notices to a Notifier; only notifier.dart
    // and the platform implementations themselves call the plugin side.
    final sep = Platform.pathSeparator;
    final platformFiles = {
      'notices${sep}notifier.dart',
      'twitch${sep}live_notifications_platform.dart',
      'sync${sep}remote_input_platform.dart',
    };
    final direct = RegExp(
      r'\.showNotice\(|\.ensurePermission\(|\bnotifier\.init\(',
    );
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (platformFiles.any(f.path.endsWith)) continue;
      if (direct.hasMatch(f.readAsStringSync())) offenders.add(f.path);
    }
    expect(offenders, isEmpty, reason: 'notify through Notifier (SUB-005)');

    // The Android background check (TWI-009) too.
    final bg = File('lib/twitch/live_notifications_platform.dart')
        .readAsStringSync();
    final check = bg.substring(
      bg.indexOf('Future<bool> runBackgroundLiveCheck('),
    );
    final body = check.substring(0, check.indexOf('\n}\n'));
    expect(body, contains('LocalNotifier('));
    expect(body, isNot(contains('.showNotice(')));
    expect(body, isNot(contains('platform.show(')));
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
      InAppNoticeKind.repair: 'lib/notices/notice_feeds.dart',
      // SRV-029: access away from home is on by default now.
      InAppNoticeKind.remoteDefault: 'lib/notices/remote_default_notice.dart',
      // DIST-073: what Kinolune OS wants its owner to know.
      InAppNoticeKind.serverSystem: 'lib/notices/server_system_notices.dart',
      // UI-048: a disc in a drive.
      InAppNoticeKind.disc: 'lib/screens/drive_disc.dart',
      // TWI-038: the phone's «on “TV”» and link cards.
      InAppNoticeKind.twitchChat: 'lib/twitch/twitch_watch_host.dart',
      // BUG-687: a message with an action, on a TV.
      InAppNoticeKind.message: 'lib/widgets/k_message.dart',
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
