// SPDX-License-Identifier: MPL-2.0
//
// DSN-033: Home's «Продолжить просмотр». A Twitch VOD is a readable card —
// its thumbnail, the channel's round avatar and name on it, the stream's
// title, «category · air date · time left» under it — also when the core
// cache does not know the VOD (a snapshot kept when it was played). Every
// still of the row is sharp whole with a bar (no UI-037 halves), and the
// time left is said once, under the card. Goldens of the VOD card on a
// phone, a desktop and a TV; refresh deliberately:
//   flutter test --update-goldens test/continue_vod_card_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/library.dart' show Progress;
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_continue_vod.dart';
import 'package:kinolune/screens/home_feed.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/watched_art.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Progress _progress(String id, {int minutes = 60}) => Progress(
  itemId: 'twitch:vod:$id',
  positionMs: const Duration(minutes: 20).inMilliseconds,
  durationMs: Duration(minutes: minutes).inMilliseconds,
  updatedAt: demoNow,
);

/// A backend whose cache does not know VOD [id]: only its position.
FakeTwitchBackend _uncached(String id) => FakeTwitchBackend(
  now: demoNow,
  progress: [TwitchProgressEntry(videoId: id, progress: _progress(id))],
);

/// A backend whose Continue row knows VOD [id] only by its position (and
/// [channel], when given), while Helix lists the VOD on its channel.
class _BareBackend extends FakeTwitchBackend {
  _BareBackend(this.id, {this.channel})
    : super(
        now: demoNow,
        channels: const [
          TwitchChannel(
            login: 'calmheron',
            displayName: 'CalmHeron',
            userId: '7001',
          ),
        ],
        videos: [_speedrun(id)],
      );

  final String id;
  final TwitchChannel? channel;

  @override
  Future<List<TwitchProgressEntry>> continueVods() async => [
    TwitchProgressEntry(videoId: id, progress: _progress(id), channel: channel),
  ];
}

TwitchVideo _speedrun(String id) => TwitchVideo(
  id: id,
  userId: '7001',
  login: 'calmheron',
  displayName: 'CalmHeron',
  title: 'Speedrun night',
  publishedAt: DateTime(2026, 12, 3, 20),
  duration: const Duration(hours: 1),
  thumbnailUrl: kDemoArtScheme,
);

ContinueEntry _entry({
  String id = 'twitch:vod:1',
  String? image,
  String? channel = 'Calm Heron',
  String? avatar,
}) => ContinueEntry(
  kind: ContinueKind.twitchVod,
  id: id,
  title: 'Campaign day 11: the long siege',
  progress: _progress('1', minutes: 300),
  imageUrl: image,
  channelName: channel,
  channelAvatarUrl: avatar,
  category: 'Starfall Tactics',
  airedAt: DateTime(2026, 12, 3, 20),
);

const _rowKey = ValueKey('vod-row');

/// Three VOD cards: a thumbnail with an avatar, no thumbnail with an
/// avatar, nothing but the position.
Widget _cards(FormFactor ff) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: const Locale('ru'),
  supportedLocales: AppLocalizations.supportedLocales,
  localizationsDelegates: kLocalizationsDelegates,
  theme: buildKinoluneTheme(ff),
  home: FormFactorScope(
    formFactor: ff,
    child: Builder(
      builder: (context) {
        final d = KDensity.of(context);
        final entries = [
          _entry(
            id: 'a',
            image: '${kDemoArtScheme}vod-a',
            avatar: '${kDemoArtScheme}avatar-a',
          ),
          _entry(id: 'b', avatar: '${kDemoArtScheme}avatar-b'),
          _entry(id: 'c', channel: null),
        ];
        return Scaffold(
          backgroundColor: KColors.bgBase,
          body: Center(
            child: RepaintBoundary(
              key: _rowKey,
              child: ColoredBox(
                color: KColors.bgBase,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: IntrinsicHeight(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final e in entries) ...[
                          if (e != entries.first) const SizedBox(width: 24),
                          LandscapeCard(
                            key: ValueKey('card-${e.id}'),
                            seed: e.id,
                            imageUrl: e.imageUrl,
                            art: e.imageUrl == null
                                ? ContinueVodArt(entry: e)
                                : null,
                            width: d.landscapeWidth,
                            title: e.title,
                            subtitle: continueVodCaption(context, e),
                            badge: e.channelName ?? 'Запись Twitch',
                            badgeLeading: e.channelName == null
                                ? null
                                : ContinueVodAvatar(
                                    key: ValueKey('avatar-${e.id}'),
                                    entry: e,
                                    size: d.isTv ? 26 : 20,
                                  ),
                            progress: e.progress.fraction,
                            remaining: 'ещё 4 ч 40 мин',
                            onTap: () {},
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  ),
);

void main() {
  group('Twitch VODs of Continue', () {
    test('a cached VOD: channel, avatar, category and air date', () async {
      final s = await twitchServices();
      final rows = await s.twitch.continueEntries().first;
      final e = rows.firstWhere((e) => e.id == 'twitch:vod:9101');
      expect(e.title, 'Campaign day 11: the long siege');
      expect(e.channelName, isNotEmpty);
      // The favourite's avatar: the core row has no channel here.
      expect(e.channelAvatarUrl, kDemoArtScheme);
      expect(e.category, isNotNull);
      expect(e.airedAt, isNotNull);
      expect(e.imageUrl, isNotNull);
    });

    test('an uncached VOD is readable once it was played', () async {
      final s = await demoServices(twitch: _uncached('42'));
      var e = (await s.twitch.continueEntries().first).single;
      // Only the position: no title, channel, thumbnail or date.
      expect(e.title, isEmpty);
      expect(e.channelName, isNull);
      expect(e.imageUrl, isNull);
      expect(e.airedAt, isNull);

      await s.twitch.rememberVod(
        TwitchVideo(
          id: '42',
          userId: '7001',
          login: 'calmheron',
          displayName: 'CalmHeron',
          title: 'Speedrun night',
          publishedAt: DateTime(2026, 12, 3, 20),
          duration: const Duration(hours: 1),
          thumbnailUrl: kDemoArtScheme,
          chapters: const [
            TwitchChapter(
              gameId: 'g1',
              gameName: 'Neon Drift',
              start: Duration.zero,
            ),
          ],
        ),
      );
      e = (await s.twitch.continueEntries().first).single;
      expect(e.title, 'Speedrun night');
      expect(e.channelName, 'CalmHeron');
      expect(e.imageUrl, isNotNull);
      expect(e.category, 'Neon Drift');
      expect(e.airedAt, DateTime(2026, 12, 3, 20));

      // Kept across restarts: a new service reads the same preferences.
      final again = await demoServices(
        twitch: _uncached('42'),
        preferences: s.preferences,
      );
      e = (await again.twitch.continueEntries().first).single;
      expect(e.title, 'Speedrun night');
    });

    test('a bare VOD is filled when a list shows it, with the avatar '
        'of a channel that is not a favourite', () async {
      final s = await demoServices(twitch: _BareBackend('42'));
      var e = (await s.twitch.continueEntries().first).single;
      expect(e.title, isEmpty);
      expect(e.channelName, isNull);

      // The channel page of a channel that is not a favourite lists it.
      await s.twitch.channelPage(
        const TwitchChannel(
          login: 'calmheron',
          displayName: 'CalmHeron',
          userId: '7001',
          avatarUrl: '${kDemoArtScheme}heron',
        ),
      );
      e = (await s.twitch.continueEntries().first).single;
      expect(e.title, 'Speedrun night');
      expect(e.channelName, 'CalmHeron');
      expect(e.channelAvatarUrl, '${kDemoArtScheme}heron');
      expect(e.imageUrl, isNotNull);
    });

    test('a bare VOD of a known channel is looked up among its VODs', () async {
      final s = await demoServices(
        twitch: _BareBackend(
          '42',
          channel: const TwitchChannel(
            login: 'calmheron',
            displayName: 'CalmHeron',
            userId: '7001',
          ),
        ),
      );
      var e = (await s.twitch.continueEntries().first).single;
      expect(e.title, 'CalmHeron');
      await pumpEventQueue();
      e = (await s.twitch.continueEntries().first).single;
      expect(e.title, 'Speedrun night');
      expect(e.imageUrl, isNotNull);
    });

    test('a snapshot kept while Continue reads them is not lost', () async {
      final s = await demoServices(twitch: _uncached('42'));
      // Both read the snapshots for the first time at once.
      await Future.wait([
        s.twitch.rememberVod(_speedrun('42')),
        s.twitch.continueEntries().first,
      ]);
      var e = (await s.twitch.continueEntries().first).single;
      expect(e.title, 'Speedrun night');
      final again = await demoServices(
        twitch: _uncached('42'),
        preferences: s.preferences,
      );
      e = (await again.twitch.continueEntries().first).single;
      expect(e.title, 'Speedrun night');
    });

    test('snapshots are capped, the oldest goes first', () async {
      final s = await demoServices(twitch: _uncached('0'));
      const cap = TwitchService.vodMetaLimit;
      for (var i = 0; i <= cap; i++) {
        await s.twitch.rememberVod(
          TwitchVideo(
            id: '$i',
            userId: 'u',
            login: 'l',
            displayName: 'L',
            title: 'VOD $i',
            publishedAt: demoNow,
            duration: const Duration(hours: 1),
          ),
        );
      }
      // VOD 0 was the oldest of cap + 1: dropped.
      final e = (await s.twitch.continueEntries().first).single;
      expect(e.title, isEmpty);
    });
  });

  group('Continue row on Home', () {
    testWidgets('a VOD card: avatar and channel on the still, '
        'time left once, no blurred half', (t) async {
      setSurface(t, const Size(2600, 1400));
      await t.pumpWidget(testApp(await twitchServices()));
      await settle(t);
      final card = find.byKey(const ValueKey('continue-twitch:vod:9101'));
      expect(card, findsOneWidget);
      expect(
        find.byKey(const ValueKey('continue-vod-avatar-twitch:vod:9101')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.byType(ProgressStill)),
        findsOneWidget,
      );
      // No «ещё N мин» chip on the still and no blurred rest.
      expect(find.byKey(const ValueKey('watched-left')), findsNothing);
      expect(find.byKey(watchedBlurKey), findsNothing);
      final texts = t
          .widgetList<Text>(
            find.descendant(of: card, matching: find.byType(Text)),
          )
          .map((w) => w.data ?? '')
          .toList();
      expect(texts, contains('Campaign day 11: the long siege'));
      // Category · date · time left, in one line.
      expect(texts.where((s) => s.contains(' · ')), hasLength(1));
    });

    testWidgets('movie and episode cards keep one time left', (t) async {
      setSurface(t, const Size(2600, 1400));
      await t.pumpWidget(testApp(await demoServices()));
      await settle(t);
      final card = find.byKey(const ValueKey('continue-show-coastline-s1e2'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.byType(ProgressStill)),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('watched-left')), findsNothing);
      expect(find.byKey(watchedBlurKey), findsNothing);
      expect(find.byType(WatchedStill), findsNothing);
    });

    testWidgets('a VOD without a thumbnail: the avatar fills the still; '
        'without an avatar, a glyph', (t) async {
      setSurface(t, const Size(1600, 500));
      await t.pumpWidget(_cards(FormFactor.desktop));
      await settle(t, 6);
      expect(find.byKey(const ValueKey('continue-vod-art-b')), findsOneWidget);
      expect(find.byKey(const ValueKey('avatar-b')), findsOneWidget);
      expect(find.byKey(const ValueKey('continue-vod-art-c')), findsOneWidget);
      expect(find.byKey(const ValueKey('avatar-c')), findsNothing);
      expect(find.text('Запись Twitch'), findsOneWidget);
      expect(find.byIcon(Icons.video_library_outlined), findsOneWidget);
      // «Starfall Tactics · 3 дек. · осталось 4 ч 40 мин» under each card.
      expect(find.textContaining('Starfall Tactics · '), findsNWidgets(3));
    });
  });

  testWidgets(
    'an avatar without a channel name shows the avatar, not a glyph',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 320,
              height: 180,
              child: ContinueVodArt(
                entry: _entry(channel: null, avatar: '${kDemoArtScheme}heron'),
              ),
            ),
          ),
        ),
      );
      await settle(t, 4);
      expect(find.byType(ContinueVodAvatar), findsOneWidget);
      expect(find.byIcon(Icons.video_library_outlined), findsNothing);
    },
  );

  testWidgets('the screen reader hears the share and the time left', (t) async {
    final semantics = t.ensureSemantics();
    setSurface(t, const Size(1600, 500));
    await t.pumpWidget(_cards(FormFactor.desktop));
    await settle(t, 6);
    expect(
      find.bySemanticsLabel(RegExp(r'просмотрено \d+ %, ещё 4 ч 40 мин')),
      findsNWidgets(3),
    );
    semantics.dispose();
  });

  group('VOD card goldens', () {
    final targets = <(String, FormFactor, Size)>[
      ('phone', FormFactor.phone, const Size(1100, 400)),
      ('desktop', FormFactor.desktop, const Size(1600, 500)),
      ('tv', FormFactor.tv, const Size(1600, 500)),
    ];
    for (final (name, ff, size) in targets) {
      testWidgets('VOD cards on $name', (t) async {
        setSurface(t, size);
        await t.pumpWidget(_cards(ff));
        await settle(t, 6);
        if (ff == FormFactor.tv) {
          await pressKey(t, LogicalKeyboardKey.arrowRight);
          await settle(t, 4);
        }
        await expectLater(
          find.byKey(_rowKey),
          matchesGoldenFile('goldens/continue_vod_card_$name.png'),
        );
      });
    }
  });
}
