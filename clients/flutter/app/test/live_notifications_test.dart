// SPDX-License-Identifier: MPL-2.0
//
// Rich "X is live" notifications (TWI-050): grouping of broadcasts that
// start together, quiet hours and "Mute channel" on a fake clock; the
// notification's deep links ("Watch", "Mute channel", a group) and the
// tap that opens the right stream. The core's watcher is faked, as in
// twitch_live_notifications_test.dart (TWI-009).

import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/notification_taps.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/live_notifications.dart';
import 'package:kinolune/twitch/live_notifications_platform.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

class _FakeSource implements LiveEventSource {
  final events = StreamController<LiveEvent>.broadcast();
  final updates = <List<LiveWatch>>[];

  @override
  Stream<LiveEvent> start(List<LiveWatch> channels, LivePower power) =>
      events.stream;

  @override
  void update(List<LiveWatch> channels) => updates.add(channels);

  @override
  void setPower(LivePower power) {}

  @override
  void pollNow() {}

  @override
  void stop() {}
}

/// Records the notices as the plugin would get them.
class _Notices implements RichLiveNotifier {
  final notices = <LiveNotice>[];

  @override
  Future<bool> init() async => true;

  @override
  Future<void> show(
    LiveAlertInfo alert, {
    required String title,
    String? body,
  }) async => fail('a rich notifier gets notices');

  @override
  Future<void> showNotice(LiveNotice notice) async => notices.add(notice);
}

/// A wall clock the test moves.
class _Clock {
  _Clock(this.now);
  DateTime now;
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

LiveAlertInfo _alert(TwitchChannel c, String stream, {String? title}) =>
    LiveAlertInfo(
      userId: c.userId!,
      login: c.login,
      displayName: c.displayName,
      streamId: stream,
      title: title ?? 'Made-up title of ${c.displayName}',
      gameName: 'Invented Game',
      startedAt: demoNow,
      detectedAt: demoNow,
      source: 'polling',
    );

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  Future<
    ({
      LiveNotificationController live,
      TwitchService twitch,
      _FakeSource source,
      _Notices notices,
      List<TwitchChannel> channels,
      MemoryPreferences prefs,
      _Clock clock,
    })
  >
  harness({DateTime? at, MemoryPreferences? prefs}) async {
    final backend = FakeTwitchBackend.demo(now: demoNow);
    final preferences = prefs ?? MemoryPreferences();
    final twitch = TwitchService(
      backend: backend,
      preferences: preferences,
      clock: () => demoNow,
    );
    await twitch.init();
    final source = _FakeSource();
    final notices = _Notices();
    // Local time: quiet hours are on the device's clock.
    final clock = _Clock(at ?? DateTime(2026, 12, 3, 20));
    final live = LiveNotificationController(
      twitch: twitch,
      preferences: preferences,
      notifier: notices,
      sourceFor: () => source,
      texts: (a) => liveTexts(en, a),
      l10n: () => en,
      clock: clock.call,
    );
    await live.init();
    final channels = backend.channels.take(3).toList();
    for (final c in channels) {
      await twitch.addFavorite(c);
    }
    await pumpEventQueue();
    expect(live.running, isTrue);
    return (
      live: live,
      twitch: twitch,
      source: source,
      notices: notices,
      channels: channels,
      prefs: preferences,
      clock: clock,
    );
  }

  group('quiet hours', () {
    test('over midnight, within a day, off and empty', () {
      const night = LiveQuietHours(on: true, from: 23 * 60, to: 8 * 60);
      expect(night.covers(DateTime(2026, 12, 3, 23, 30)), isTrue);
      expect(night.covers(DateTime(2026, 12, 4, 0, 10)), isTrue);
      expect(night.covers(DateTime(2026, 12, 4, 7, 59)), isTrue);
      expect(night.covers(DateTime(2026, 12, 4, 8)), isFalse);
      expect(night.covers(DateTime(2026, 12, 3, 22, 59)), isFalse);
      const lunch = LiveQuietHours(on: true, from: 12 * 60, to: 13 * 60);
      expect(lunch.covers(DateTime(2026, 12, 3, 12, 30)), isTrue);
      expect(lunch.covers(DateTime(2026, 12, 3, 13, 30)), isFalse);
      expect(
        night.copyWith(on: false).covers(DateTime(2026, 12, 4, 1)),
        isFalse,
      );
      expect(
        const LiveQuietHours(on: true, from: 60, to: 60).covers(DateTime(1)),
        isFalse,
      );
    });

    test('stored as text; garbage is off', () {
      const q = LiveQuietHours(on: true, from: 22 * 60 + 30, to: 7 * 60);
      expect(LiveQuietHours.parse(q.encode()), q);
      for (final bad in [null, '', '1,2', 'a,b,c', '1,1440,0', '1,-1,0']) {
        expect(LiveQuietHours.parse(bad), LiveQuietHours.off, reason: bad);
      }
    });

    test('silent inside, with sound outside; remembered', () async {
      final h = await harness(at: DateTime(2026, 12, 3, 23, 30));
      await h.live.setQuietHours(
        const LiveQuietHours(on: true, from: 23 * 60, to: 8 * 60),
      );
      h.source.events.add(LiveEvent.alert(_alert(h.channels[0], 'a1')));
      await pumpEventQueue();
      expect(h.notices.notices.single.quiet, isTrue);

      h.clock.now = DateTime(2026, 12, 4, 9);
      h.source.events.add(LiveEvent.alert(_alert(h.channels[1], 'b1')));
      await pumpEventQueue();
      expect(h.notices.notices.last.quiet, isFalse);

      expect(await h.prefs.read(kLiveQuietHoursKey), '1,1380,480');
      final again = await harness(prefs: h.prefs);
      expect(again.live.quietHours.on, isTrue);
      await again.live.setQuietHours(LiveQuietHours.off);
      expect(await h.prefs.read(kLiveQuietHoursKey), isNull);
    });
  });

  group('grouping on a fake clock', () {
    test('one poll, one notification; later ones start anew', () async {
      final h = await harness();
      final [a, b, c] = h.channels;
      h.source.events
        ..add(LiveEvent.alert(_alert(a, 'a1')))
        ..add(LiveEvent.alert(_alert(b, 'b1')));
      await pumpEventQueue();
      expect(h.notices.notices, hasLength(2));
      final single = h.notices.notices.first;
      final group = h.notices.notices.last;
      expect(single.grouped, isFalse);
      // The group replaces the single: the same notification id.
      expect(group.id, single.id);
      expect(group.grouped, isTrue);
      expect(group.title, '2 channels are live');
      expect(group.body, '${a.displayName}, ${b.displayName}');
      expect(group.lines, [
        '${a.displayName} — Made-up title of ${a.displayName}',
        '${b.displayName} — Made-up title of ${b.displayName}',
      ]);
      expect(LiveNotificationLink.parse(group.payload), isA<LiveGroupLink>());

      // Within the window (EventSub a little later): still the same group.
      h.clock.advance(const Duration(seconds: 40));
      h.source.events.add(LiveEvent.alert(_alert(c, 'c1')));
      await pumpEventQueue();
      expect(h.notices.notices.last.id, single.id);
      expect(h.notices.notices.last.alerts, hasLength(3));

      // After the window: a notification of its own.
      h.clock.advance(kLiveGroupWindow);
      h.source.events.add(LiveEvent.alert(_alert(a, 'a2')));
      await pumpEventQueue();
      final next = h.notices.notices.last;
      expect(next.grouped, isFalse);
      expect(next.id, isNot(single.id));
      expect(h.live.shown, hasLength(4));
    });

    test('the same broadcast twice is one notification', () async {
      final h = await harness();
      final a = h.channels.first;
      h.source.events
        ..add(LiveEvent.alert(_alert(a, 'a1')))
        ..add(LiveEvent.alert(_alert(a, 'a1')));
      await pumpEventQueue();
      expect(h.notices.notices, hasLength(1));
    });

    test('a single shows frame, title and category', () async {
      final h = await harness();
      final a = h.channels.first;
      h.source.events.add(
        LiveEvent.alert(_alert(a, 'a1', title: 'Speedrun night')),
      );
      await pumpEventQueue();
      final n = h.notices.notices.single;
      expect(n.title, '${a.displayName} is live');
      expect(n.body, 'Speedrun night');
      expect(n.category, 'Invented Game');
      expect(n.frameUrl, startsWith(liveFrameUrl(a.login)));
      expect(isTwitchLivePreview(n.frameUrl!), isTrue);
      expect(LiveNotificationLink.parse(n.payload), LiveWatchLink(a.login));
    });

    test('the background check groups what it found', () {
      final channels = FakeTwitchBackend.demo(now: demoNow).channels;
      final found = [_alert(channels[0], 'x1'), _alert(channels[1], 'y1')];
      final notices = liveNoticesOf(
        en,
        found,
        now: DateTime(2026, 12, 4, 2),
        quietHours: const LiveQuietHours(on: true),
      );
      expect(notices.single.grouped, isTrue);
      expect(notices.single.quiet, isTrue);
      expect(liveNoticesOf(en, const [], now: demoNow), isEmpty);
    });
  });

  group('mute channel', () {
    test('turns the bell off; its next broadcast is silent', () async {
      final h = await harness();
      final [a, b, _] = h.channels;
      await h.live.muteChannel(a.login.toUpperCase());
      await pumpEventQueue();
      expect(h.twitch.notifyOf(a.login), isFalse);
      expect(
        h.source.updates.last.firstWhere((w) => w.userId == a.userId).notify,
        isFalse,
      );
      h.source.events.add(LiveEvent.alert(_alert(a, 'a1')));
      await pumpEventQueue();
      expect(h.notices.notices, isEmpty);
      h.source.events.add(LiveEvent.alert(_alert(b, 'b1')));
      await pumpEventQueue();
      expect(h.notices.notices.single.alerts.single.login, b.login);
    });
  });

  group('deep links', () {
    test('watch, mute and group', () {
      final watch = liveWatchLink('LunaForge');
      expect(watch, 'kinolune://twitch/live/lunaforge');
      expect(
        LiveNotificationLink.parse(watch),
        const LiveWatchLink('lunaforge'),
      );
      expect(
        LiveNotificationLink.parse(watch, actionId: kLiveActionWatch),
        const LiveWatchLink('lunaforge'),
      );
      expect(
        LiveNotificationLink.parse(watch, actionId: kLiveActionMute),
        const LiveMuteLink('lunaforge'),
      );
      // The tap router carries the button inside the link.
      final muted = withNotificationAction(watch, kLiveActionMute)!;
      expect(
        LiveNotificationLink.parse(muted),
        const LiveMuteLink('lunaforge'),
      );
      expect(withNotificationAction(watch, null), watch);
      expect(
        withNotificationAction('twitch/channel/x', kLiveActionMute),
        'twitch/channel/x',
      );

      final group = liveGroupLink(['lunaforge', 'NovaMarsh']);
      expect(
        LiveNotificationLink.parse(group),
        const LiveGroupLink(['lunaforge', 'novamarsh']),
      );
      expect(
        LiveNotificationLink.parse(group, actionId: kLiveActionWatch),
        const LiveWatchLink('lunaforge'),
      );

      // The app's own link parser agrees: the same stream.
      final app = AppLink.parse(watch);
      expect(app, isA<TwitchLiveLink>());
      expect((app! as TwitchLiveLink).login, 'lunaforge');

      for (final bad in [
        'twitch/channel/lunaforge',
        'kinolune://channel/lunaforge',
        'kinolune://twitch/vod/1',
        'kinolune://twitch/live/no-dashes',
        'kinolune://twitch/live?c=',
        'https://twitch.tv/lunaforge',
      ]) {
        expect(LiveNotificationLink.parse(bad), isNull, reason: bad);
      }
    });

    test('platform details: buttons, frame, quiet channel', () {
      final channels = FakeTwitchBackend.demo(now: demoNow).channels;
      final one = liveNoticeOf(en, [_alert(channels[0], 'a1')], now: demoNow);
      final d = liveNotificationDetails(one, en, frame: '/tmp/frame.jpg');
      expect(d.android!.actions!.map((a) => a.id), [
        kLiveActionWatch,
        kLiveActionMute,
      ]);
      expect(d.android!.styleInformation, isA<BigPictureStyleInformation>());
      expect(d.android!.channelId, kLiveChannelId);
      expect(d.linux!.actions.map((a) => a.key), [
        kLiveActionWatch,
        kLiveActionMute,
      ]);
      expect(d.linux!.icon, isA<FilePathLinuxIcon>());
      expect(d.macOS!.attachments, hasLength(1));
      // EXT-003: the button of iOS and of the watch is in the category; in
      // front the app shows its own banner.
      expect(d.iOS!.categoryIdentifier, kLiveCategory);
      expect(d.iOS!.attachments, hasLength(1));
      expect(d.iOS!.presentBanner, isFalse);
      expect(d.iOS!.presentSound, isTrue);

      final group = liveNoticeOf(
        en,
        [_alert(channels[0], 'a1'), _alert(channels[1], 'b1')],
        now: DateTime(2026, 12, 4, 1),
        quietHours: const LiveQuietHours(on: true),
      );
      final g = liveNotificationDetails(group, en);
      expect(g.android!.channelId, kLiveQuietChannelId);
      expect(g.android!.silent, isTrue);
      expect(g.android!.styleInformation, isA<InboxStyleInformation>());
      expect(g.android!.actions!.map((a) => a.id), [kLiveActionWatch]);
      expect(g.linux!.suppressSound, isTrue);
      expect(g.iOS!.categoryIdentifier, isNull, reason: 'not one channel');
      expect(g.iOS!.presentSound, isFalse);
      expect(g.iOS!.interruptionLevel, InterruptionLevel.passive);
    });

    testWidgets('"Watch" opens that stream; "Mute" turns the bell off', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final s = await demoServices(advancedSettings: true);
      await s.setShowTwitch(true);
      final played = <String?>[];
      Future<void> player(BuildContext _, TwitchPlayTarget target) async =>
          played.add(target.login);
      s.twitch
        ..nativePlayer = player
        ..embedPlayer = player;
      final channel = (s.twitch.backend as FakeTwitchBackend).channels.first;
      await s.twitch.addFavorite(channel);
      // Before the app listens: as when the tap launched it.
      NotificationTaps.instance.handleResponse(
        liveWatchLink(channel.login),
        kLiveActionWatch,
      );
      await t.pumpWidget(testApp(s, section: Section.settings));
      await settle(t, 6);
      expect(played, [channel.login]);

      NotificationTaps.instance.handleResponse(
        liveWatchLink(channel.login),
        kLiveActionMute,
      );
      await settle(t, 4);
      expect(played, hasLength(1));
      expect(s.twitch.notifyOf(channel.login), isFalse);

      // A group: Home, where "Live now" lists them.
      NotificationTaps.instance.handle(liveGroupLink([channel.login, 'x']));
      await settle(t, 4);
      expect(played, hasLength(1));
      expect(
        t.state<AppShellState>(find.byType(AppShell)).section,
        Section.home,
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  // BUG-267: nothing plays under the App Lock pad or «who is watching?».
  for (final picker in [false, true]) {
    testWidgets('"Watch" waits: ${picker ? 'who is watching' : 'App Lock'}', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final prefs = MemoryPreferences()
        ..values[Preferences.profilesPickerOnStart] = '$picker'
        ..values[Preferences.profilesAppLock] = '${!picker}';
      final s = await demoServices(
        preferences: prefs,
        profiles: FakeProfiles.demo(),
      );
      await s.setShowTwitch(true);
      expect(s.profileControl.locked, !picker);
      expect(s.profileControl.pickerPending, picker);
      final played = <String?>[];
      Future<void> player(BuildContext _, TwitchPlayTarget target) async =>
          played.add(target.login);
      s.twitch
        ..nativePlayer = player
        ..embedPlayer = player;
      final channel = (s.twitch.backend as FakeTwitchBackend).channels.first;
      await s.twitch.addFavorite(channel);
      await t.pumpWidget(testApp(s));
      await settle(t, 6);
      NotificationTaps.instance.handleResponse(
        liveWatchLink(channel.login),
        kLiveActionWatch,
      );
      await settle(t, 6);
      expect(played, isEmpty);
      // «Mute channel» opens nothing: at once.
      NotificationTaps.instance.handleResponse(
        liveWatchLink(channel.login),
        kLiveActionMute,
      );
      await settle(t, 4);
      expect(s.twitch.notifyOf(channel.login), isFalse);

      if (picker) {
        await t.tap(find.byKey(const ValueKey('profile-pick-2'))); // Sam
      } else {
        await s.profileControl.unlockApp('1234');
      }
      await settle(t, 12);
      expect(played, [channel.login]);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('Settings: quiet hours switch and span', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices(advancedSettings: true);
    await s.twitch.addFavorite(
      (s.twitch.backend as FakeTwitchBackend).channels.first,
    );
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t, 8);
    // DSN-029: in the «twitch» group of Settings.
    await openSettingsGroup(t, 'twitch');
    final tile = find.byKey(const ValueKey('settings-twitch-live-quiet-hours'));
    final page = settingsContent();
    await t.scrollUntilVisible(tile, 200, scrollable: page);
    await settle(t, 3);
    expect(
      find.descendant(
        of: tile,
        matching: find.text(en.settingsTwitchLiveQuietHoursOff),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('settings-twitch-live-quiet-from')),
      findsNothing,
    );
    await t.tap(tile);
    await settle(t, 3);
    expect(s.liveNotifications.quietHours.on, isTrue);
    expect(
      find.descendant(of: tile, matching: find.textContaining('without sound')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('settings-twitch-live-quiet-from')),
      findsOneWidget,
    );
    // Notifications off: no quiet hours to set.
    await s.liveNotifications.setEnabled(false);
    await settle(t, 3);
    expect(tile, findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a phone picks the hour on wheels, in our window', (t) async {
    setSurface(t, const Size(375, 667));
    final s = await demoServices();
    await s.twitch.addFavorite(
      (s.twitch.backend as FakeTwitchBackend).channels.first,
    );
    await s.liveNotifications.setQuietHours(
      s.liveNotifications.quietHours.copyWith(on: true),
    );
    await t.pumpWidget(
      testApp(s, section: Section.settings, formFactor: FormFactor.phone),
    );
    await settle(t, 8);
    await openSettingsGroup(t, 'twitch');
    final from = find.byKey(const ValueKey('settings-twitch-live-quiet-from'));
    await t.ensureVisible(from);
    await settle(t, 2);
    await t.tap(from);
    await settle(t, 4);
    expect(find.byKey(const ValueKey('time-window')), findsOneWidget);
    // One row up on the wheel of hours: 23 → 22.
    final wheels = t.getRect(find.byKey(const ValueKey('time-window-wheels')));
    await t.dragFrom(
      wheels.centerLeft + Offset(wheels.width * .3, 0),
      const Offset(0, 40),
    );
    await settle(t, 8);
    await t.tap(find.byKey(const ValueKey('time-window-done')));
    await settle(t, 3);
    expect(s.liveNotifications.quietHours.from ~/ 60, 22);
    expect(t.takeException(), isNull);
  });
}
