// SPDX-License-Identifier: MPL-2.0
//
// BUG-267: the lock screen of a phone is seen without the PIN of the app, so
// a film has no name there while App Lock or the profile's PIN is on.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/branding.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/player.dart' show SystemMediaSession;
import 'package:kinolune/platform/session_cover.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:pa_player/pa_player.dart'
    show MediaSessionInfo, MediaSessionKind;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  const channel = MethodChannel('test/session-cover');

  /// The titles the system was told, in order.
  Future<(SystemMediaSession, ProfileController, List<Object?>)> start([
    FakeProfiles? store,
  ]) async {
    final titles = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (c) async {
      if (c.method == 'update') titles.add((c.arguments as Map)['title']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final profiles = ProfileController(
      store: store ?? FakeProfiles(),
      preferences: MemoryPreferences(),
    );
    await profiles.init();
    final session = SystemMediaSession(channel: channel, enabled: true);
    session
        .claim((_, _) {})
        .update(
          const MediaSessionInfo(
            kind: MediaSessionKind.video,
            title: 'Harbor Lights',
          ),
        );
    return (session, profiles, titles);
  }

  for (final phone in [
    TargetPlatform.iOS,
    TargetPlatform.android,
    // DSN-078: MPRIS, on the panel all the time.
    TargetPlatform.linux,
  ]) {
    test('a PIN covers the film that plays, on ${phone.name}', () async {
      debugDefaultTargetPlatformOverride = phone;
      final (session, profiles, titles) = await start();
      final cover = SessionCover(profiles, session: session)..start();
      expect(titles, ['Harbor Lights'], reason: 'nothing asks for a PIN');

      await profiles.setPin(profiles.active!.id, '2468');
      expect(titles.last, kAppName);
      await profiles.setAppLock(true);
      expect(titles.last, kAppName);
      await profiles.setAppLock(false);
      await profiles.setPin(profiles.active!.id, null);
      expect(titles.last, 'Harbor Lights');

      cover.dispose();
      expect(session.coverVideo, isNull);
    });
  }

  test('Linux covers a children\'s profile too, without a PIN', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final (session, profiles, titles) = await start(
      FakeProfiles.demo(kidActive: true),
    );
    SessionCover(profiles, session: session).start();
    expect(profiles.mayLeaveApp, isTrue);
    expect(titles.last, kAppName);
  });

  test('a computer keeps the title', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (session, profiles, titles) = await start();
    SessionCover(profiles, session: session).start();
    await profiles.setPin(profiles.active!.id, '2468');
    expect(titles, ['Harbor Lights']);
  });
}
