// SPDX-License-Identifier: MPL-2.0
//
// TWI-043: live previews are fresh on every open of the Streams section.
// A Twitch preview keeps its URL while the frame changes, so the URL gets
// a version from the fetch time and skips the artwork disk cache; Home
// fetches the live list again when the section is opened, when its tab is
// picked and every few minutes while it is on screen.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/library.dart' show ArtworkCache;
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/widgets/artwork_image.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _template =
    'https://static-cdn.jtvnw.net/previews-ttv/live_user_pixel_fox-{width}x{height}.jpg';

class _NoCache implements ArtworkCache {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;

  @override
  String? cachedScreen(String url, {required int width}) => null;

  @override
  Future<String?> resolveScreen(String url, {required int width}) async => null;
}

int _streams(FakeTwitchBackend b) =>
    b.calls.where((c) => c == 'streams').length;

void main() {
  group('preview URL', () {
    test('a live preview is recognised; avatars and box art are not', () {
      expect(
        isTwitchLivePreview(
          'https://static-cdn.jtvnw.net/previews-ttv/live_user_a-640x360.jpg',
        ),
        isTrue,
      );
      expect(
        isTwitchLivePreview(
          'https://static-cdn.jtvnw.net/jtv_user_pictures/a-300x300.png',
        ),
        isFalse,
      );
      expect(
        isTwitchLivePreview(
          'https://static-cdn.jtvnw.net/ttv-boxart/33214-285x380.jpg',
        ),
        isFalse,
      );
      expect(
        isTwitchLivePreview('https://example.org/previews-ttv/a.jpg'),
        isFalse,
      );
    });

    test('the version follows the fetch time, a minute per step', () {
      final t = DateTime.utc(2026, 11, 27, 12, 0, 10);
      final a = twitchLivePreview(_template, 640, 360, fetchedAt: t)!;
      expect(
        a,
        startsWith(
          'https://static-cdn.jtvnw.net/previews-ttv/live_user_pixel_fox-640x360.jpg?v=',
        ),
      );
      final sameMinute = twitchLivePreview(
        _template,
        640,
        360,
        fetchedAt: t.add(const Duration(seconds: 30)),
      );
      expect(sameMinute, a);
      final later = twitchLivePreview(
        _template,
        640,
        360,
        fetchedAt: t.add(const Duration(minutes: 5)),
      );
      expect(later, isNot(a));
      // Days later the URL is another one: an old frame cannot come back.
      expect(
        twitchLivePreview(
          _template,
          640,
          360,
          fetchedAt: t.add(const Duration(days: 5)),
        ),
        isNot(a),
      );
    });

    test('without a fetch time, other images and empty templates as is', () {
      expect(
        twitchLivePreview(_template, 320, 180),
        'https://static-cdn.jtvnw.net/previews-ttv/live_user_pixel_fox-320x180.jpg',
      );
      const box =
          'https://static-cdn.jtvnw.net/ttv-boxart/1-{width}x{height}.jpg';
      expect(
        twitchLivePreview(box, 10, 20, fetchedAt: DateTime(2026)),
        'https://static-cdn.jtvnw.net/ttv-boxart/1-10x20.jpg',
      );
      expect(twitchLivePreview(null, 1, 1, fetchedAt: DateTime(2026)), isNull);
      expect(twitchLivePreview('', 1, 1, fetchedAt: DateTime(2026)), isNull);
    });

    test('a stream card asks for the versioned frame', () {
      final s = TwitchStream(
        userId: '1',
        login: 'pixel_fox',
        displayName: 'Pixel Fox',
        title: 't',
        viewers: 1,
        thumbnailUrl: _template,
        fetchedAt: DateTime.utc(2026, 11, 27),
      );
      expect(s.preview(640, 360), contains('-640x360.jpg?v='));
    });

    test('live previews skip the disk cache; other art keeps it', () {
      final cache = _NoCache();
      final preview = artworkSource(
        twitchLivePreview(_template, 640, 360, fetchedAt: DateTime(2026))!,
        cache: cache,
      );
      expect(preview, isA<NetworkImage>());
      final avatar = artworkSource(
        'https://static-cdn.jtvnw.net/jtv_user_pictures/a-300x300.png',
        cache: cache,
      );
      expect(avatar, isA<CachedArtworkImage>());
    });
  });

  group('Home reloads the live list', () {
    testWidgets('on every open of the section and of the Home tab', (t) async {
      setSurface(t, const Size(1280, 800));
      final backend = FakeTwitchBackend.demo(now: demoNow);
      final services = await twitchServices(twitch: backend);
      await t.pumpWidget(testApp(services, section: Section.twitch));
      await settle(t);
      final first = _streams(backend);
      expect(first, greaterThan(0));

      final shell = t.state<AppShellState>(find.byType(AppShell));
      // Another section (not Home: its «Сейчас в эфире» row, TWI-046,
      // asks Helix by itself).
      shell.select(Section.movies);
      await settle(t);
      expect(_streams(backend), first, reason: 'hidden: no reload');
      shell.select(Section.twitch);
      await settle(t);
      final reopened = _streams(backend);
      expect(reopened, greaterThan(first));

      await t.tap(find.byKey(const ValueKey('twitch-tab-channels')));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('twitch-tab-home')));
      await settle(t);
      expect(_streams(backend), greaterThan(reopened));

      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('every two minutes while Home is on screen only', (t) async {
      setSurface(t, const Size(1280, 800));
      final backend = FakeTwitchBackend.demo(now: demoNow);
      final services = await twitchServices(twitch: backend);
      await t.pumpWidget(testApp(services, section: Section.twitch));
      await settle(t);
      final before = _streams(backend);
      await t.pump(const Duration(minutes: 2));
      await settle(t);
      final ticked = _streams(backend);
      expect(ticked, greaterThan(before));

      // Another section is shown: the timer does not fetch.
      t.state<AppShellState>(find.byType(AppShell)).select(Section.movies);
      await settle(t);
      final hidden = _streams(backend);
      await t.pump(const Duration(minutes: 5));
      await settle(t);
      expect(_streams(backend), hidden);

      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}
