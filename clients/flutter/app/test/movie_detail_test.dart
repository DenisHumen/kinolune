// SPDX-License-Identifier: MPL-2.0
//
// Movie Detail (UI-009): golden images on the four densities, initial focus
// on Play/Resume, technical badges as text, the version picker on Play,
// hidden rows without data and the sections below the hero. The goldens
// use the default test font, like test/home_golden_test.dart. Refresh
// deliberately:
//   flutter test --update-goldens test/movie_detail_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/l10n/app_localizations.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_sections.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 11, 14, 20);

const _hd = '/media/Movies/Arrival (2016)/Arrival.2016.1080p.mkv';
const _uhd = '/media/Movies/Arrival (2016)/Arrival.2016.2160p.DV.mkv';

final _arrival = LibraryItem(
  id: 'm-arrival',
  kind: ItemKind.movie,
  title: 'Arrival',
  year: 2016,
  overview: 'A linguist is recruited to talk to visitors.',
  filePath: _uhd,
  durationMs: 116 * 60000,
  addedAt: _now,
  matchConfidence: .97,
  versionCount: 2,
);

/// BUG-095: a long title and overview, so the hero column overflows.
final _tall = LibraryItem(
  id: 'm-tall',
  kind: ItemKind.movie,
  title: 'A Rather Long Example Title For A Narrow Phone',
  year: 2016,
  overview:
      'A linguist is recruited to talk to visitors. She works day and night '
      'with a small team, learns their written language, starts to see '
      'time differently and has to decide what to tell the world before '
      'the generals run out of patience. The overview runs long on purpose.',
  filePath: '/media/Movies/tall.mkv',
  durationMs: 116 * 60000,
  addedAt: _now,
);

const _iphone = Size(390, 844);

final _plain = LibraryItem(
  id: 'm-plain',
  kind: ItemKind.movie,
  title: 'Plain Film',
  year: 1999,
  filePath: '/media/Movies/plain.avi',
  addedAt: _now,
);

const _arrivalDetails = ItemDetails(
  genres: ['Drama', 'Sci-Fi'],
  runtimeMs: 116 * 60000,
  ratings: [ExternalRating(source: 'tmdb', value: 7.6, votes: 18000)],
  credits: [
    CreditPerson(name: 'Ann Example', character: 'Louise'),
    CreditPerson(name: 'Bob Example', character: 'Ian'),
    CreditPerson(name: 'Carl Example', crew: true, job: 'Director'),
  ],
  extras: [
    MediaExtra(
      title: 'Arrival Trailer',
      kind: MediaExtraKind.trailer,
      filePath: '/media/Movies/Arrival (2016)/Trailers/Arrival Trailer.mkv',
      durationMs: 150000,
    ),
  ],
  tech: TechInfo(
    container: 'matroska,webm',
    sizeBytes: 48000000000,
    durationMs: 116 * 60000,
    videoCodec: 'hevc',
    videoProfile: 'Main 10',
    width: 3840,
    height: 1600,
    bitDepth: 10,
    frameRate: 23.976,
    hdr: [HdrFormat.dolbyVision, HdrFormat.hdr10],
    audioFormats: ['truehd', 'atmos', 'ac3'],
    audioLanguages: ['eng'],
    subtitleLanguages: ['eng', 'rus'],
    filePath: _uhd,
  ),
);

Future<AppServices> _services({
  Map<String, ItemDetails> details = const {},
  List<Progress> progress = const [],
  List<LibraryItem> items = const [],
}) async {
  final lib = FakeLibrary.items(
    [_arrival, _plain, ...items],
    progress: progress,
    details: details,
    versions: {
      'm-arrival': const [
        MediaVersion(
          id: 'v-uhd',
          label: '4K · DV',
          resolution: '4K',
          hdr: 'DV',
          filePath: _uhd,
        ),
        MediaVersion(
          id: 'v-hd',
          label: '1080p',
          resolution: '1080p',
          filePath: _hd,
        ),
      ],
    },
  );
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => _now,
  );
  await s.init();
  return s;
}

Future<void> _open(
  WidgetTester t,
  AppServices s,
  String title, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
}) async {
  setSurface(t, size);
  await t.pumpWidget(testApp(s, formFactor: ff, section: Section.movies));
  await settle(t, 10);
  await tapPoster(t, title);
  await settle(t, 10);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The button that has the primary focus, if any.
KButton? _focusedButton() => FocusManager.instance.primaryFocus?.context
    ?.findAncestorWidgetOfExactType<KButton>();

void main() {
  test('an extra that only repeats the film is called by its kind', () {
    final l = lookupAppLocalizations(const Locale('en'));
    const item = LibraryItem(
      id: 'm',
      kind: ItemKind.movie,
      title: 'Сигнальная лампа',
      originalTitle: 'Signal Lamp',
      filePath: '/m.mkv',
    );
    String name(String title, [MediaExtraKind kind = MediaExtraKind.trailer]) =>
        extraTitle(
          l,
          item,
          MediaExtra(title: title, kind: kind, filePath: '/x.mkv'),
        );
    expect(name('Signal Lamp (2019)-trailer'), 'Trailer');
    expect(name('Signal.Lamp-trailer2'), 'Trailer');
    expect(name('Ein Licht (2019) [1080p]-trailer'), 'Trailer');
    expect(name('trailer'), 'Trailer');
    // Its own name stays, without the mark of the kind.
    expect(name('On the pier', MediaExtraKind.behindTheScenes), 'On the pier');
    expect(
      name('Building the lamp-featurette', MediaExtraKind.featurette),
      'Building the lamp',
    );
    expect(name('The last interview'), 'The last interview');
  });

  test('badges are text: resolution, HDR and audio, no logos', () {
    expect(techBadges(_arrivalDetails.tech, null), [
      '4K',
      'Dolby Vision',
      'Atmos',
      'TrueHD',
    ]);
    expect(
      techBadges(
        const TechInfo(width: 1920, height: 1080, audioFormats: ['eac3']),
        null,
      ),
      ['1080p', 'DD+'],
    );
    // Not probed yet: what the release name says.
    expect(
      techBadges(
        null,
        const MediaVersion(
          id: 'v',
          label: '4K · DV',
          resolution: '4K',
          hdr: 'DV',
          filePath: _uhd,
        ),
      ),
      ['4K', 'Dolby Vision'],
    );
    expect(techBadges(null, null), isEmpty);
  });

  // BUG-384: the only button of the header took the title and the facts into
  // its own node, and VoiceOver read all of it as one button.
  testWidgets('the play button is a node of its own on a phone', (t) async {
    final semantics = t.ensureSemantics();
    final s = await _services();
    await _open(t, s, 'Plain Film', ff: FormFactor.phone, size: _iphone);
    final node = t.getSemantics(find.byKey(detailPlayKey));
    final data = node.getSemanticsData();
    expect(data.label, t.widget<KButton>(find.byKey(detailPlayKey)).label);
    expect(data.flagsCollection.isButton, isTrue);
    expect(node.rect.height, lessThan(80));
    await _close(t);
    semantics.dispose();
  });

  group('golden', () {
    final densities = <(String, FormFactor, Size)>[
      ('phone', FormFactor.phone, const Size(390, 844)),
      ('tablet', FormFactor.phone, const Size(820, 1180)),
      ('desktop', FormFactor.desktop, const Size(1280, 800)),
      ('tv', FormFactor.tv, const Size(960, 540)),
    ];
    for (final (name, ff, size) in densities) {
      testWidgets('movie detail on $name', (t) async {
        final s = await _services(
          details: {'m-arrival': _arrivalDetails},
          progress: [
            Progress(
              itemId: 'm-arrival',
              positionMs: 5025000,
              durationMs: 116 * 60000,
              updatedAt: _now.subtract(const Duration(minutes: 5)),
            ),
          ],
        );
        await _open(t, s, 'Arrival', ff: ff, size: size);
        expect(find.byType(MovieDetailScreen), findsOneWidget);
        await expectLater(
          find.byKey(screenshotKey),
          matchesGoldenFile('goldens/movie_detail_$name.png'),
        );
        await _close(t);
      });
    }
  });

  // BUG-095: an iPhone in portrait (390 pt, notch 59 pt): a two-line title,
  // a long overview and a started film make the title column taller than
  // the backdrop, so it grows upward; it must stop under the back button.
  testWidgets('iPhone: the title stays under the back button', (t) async {
    final s = await _services(
      details: {'m-tall': _arrivalDetails},
      progress: [
        Progress(
          itemId: 'm-tall',
          positionMs: 5025000,
          durationMs: 116 * 60000,
          updatedAt: _now.subtract(const Duration(minutes: 5)),
        ),
      ],
      items: [_tall],
    );
    t.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    t.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
    await _open(t, s, _tall.title, ff: FormFactor.phone, size: _iphone);
    final back = t.getRect(find.byType(BackButtonIcon));
    final title = t.getRect(find.byType(DetailTitle));
    expect(back.top, greaterThanOrEqualTo(59), reason: 'under the notch');
    expect(
      title.top,
      greaterThanOrEqualTo(back.bottom),
      reason: 'title $title overlaps the back button $back',
    );
    await expectLater(
      find.byKey(screenshotKey),
      matchesGoldenFile('goldens/movie_detail_iphone.png'),
    );

    // BUG-244: the page scrolls under the button, the button stays.
    await t.drag(find.byType(CustomScrollView), const Offset(0, -200));
    await t.pump();
    expect(t.getRect(find.byType(DetailTitle)).top, lessThan(title.top - 50));
    expect(t.getRect(find.byType(BackButtonIcon)), back);
    await _close(t);
  });

  for (final (name, ff, size) in const [
    ('desktop', FormFactor.desktop, Size(1280, 800)),
    ('tv', FormFactor.tv, Size(960, 540)),
  ]) {
    testWidgets('initial focus is on Play/Resume on $name', (t) async {
      final s = await _services(
        details: {'m-arrival': _arrivalDetails},
        progress: [
          Progress(
            itemId: 'm-arrival',
            positionMs: 5025000,
            durationMs: 116 * 60000,
            updatedAt: _now,
          ),
        ],
      );
      await _open(t, s, 'Arrival', ff: ff, size: size);
      expect(_focusedButton()?.key, detailPlayKey);
      expect(find.text('Resume 1:23:45'), findsOneWidget);
      await _close(t);
    });
  }

  testWidgets('initial focus is on Play without details (v0 data)', (t) async {
    final s = await _services();
    await _open(
      t,
      s,
      'Plain Film',
      ff: FormFactor.tv,
      size: const Size(960, 540),
    );
    expect(_focusedButton()?.key, detailPlayKey);
    expect(find.text('Play'), findsOneWidget);
    await _close(t);
  });

  testWidgets('hero: badges, ratings, resume line, trailer', (t) async {
    final s = await _services(
      details: {'m-arrival': _arrivalDetails},
      progress: [
        Progress(
          itemId: 'm-arrival',
          positionMs: 5025000,
          durationMs: 116 * 60000,
          updatedAt: _now.subtract(const Duration(minutes: 5)),
        ),
      ],
    );
    await _open(t, s, 'Arrival');
    for (final b in ['4K', 'Dolby Vision', 'Atmos', 'TrueHD']) {
      expect(
        find.descendant(of: find.byType(TechBadge), matching: find.text(b)),
        findsOneWidget,
        reason: b,
      );
    }
    expect(
      find.descendant(of: find.byType(TechBadge), matching: find.byType(Image)),
      findsNothing,
      reason: 'badges are text, no logos',
    );
    expect(find.text('TMDB 7.6'), findsOneWidget);
    // DSN-054: the button says where it goes on from, nothing repeats it.
    expect(find.text('Resume 1:23:45'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-resume-source')), findsNothing);
    expect(find.textContaining('Drama, Sci-Fi'), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-trailer')), findsOneWidget);
    expect(find.byKey(const ValueKey('detail-favorite')), findsOneWidget);

    // Sections below the hero.
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('detail-tech')),
      300,
      scrollable: find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settle(t, 4);
    expect(find.text('Cast & Crew'), findsOneWidget);
    expect(find.text('Ann Example'), findsOneWidget);
    expect(find.text('Louise'), findsOneWidget);
    expect(find.text('Director'), findsOneWidget);
    // The extra called after the film goes by its kind.
    expect(find.text('Arrival Trailer'), findsNothing);
    expect(find.text('Technical info'), findsOneWidget);
    await showClearOfBar(t, find.byKey(const ValueKey('detail-tech-fold')));
    await t.tap(find.byKey(const ValueKey('detail-tech-fold')));
    await settle(t, 4);
    expect(find.text('48.0 GB'), findsOneWidget);
    expect(
      find.textContaining('HEVC\u00a0Main\u00a010  ·  3840×1600  ·  10-bit'),
      findsOneWidget,
    );
    expect(find.text('ENG, RUS'), findsOneWidget);
    await _close(t);
  });

  testWidgets('BUG-690: a remote opens the facts of the file and sees them', (
    t,
  ) async {
    final s = await _services(details: {'m-arrival': _arrivalDetails});
    await _open(t, s, 'Arrival', ff: FormFactor.tv, size: const Size(960, 540));
    final fold = find.byKey(const ValueKey('detail-tech-fold'));
    bool onLine() {
      final c = FocusManager.instance.primaryFocus?.context;
      return c != null &&
          find
              .descendant(
                of: fold,
                matching: find.byElementPredicate((e) => e == c),
                matchRoot: true,
              )
              .evaluate()
              .isNotEmpty;
    }

    for (var i = 0; i < 12 && !onLine(); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 20);
    }
    expect(onLine(), isTrue);

    void allSeen() {
      final panel = t.getRect(find.byKey(const ValueKey('detail-tech')));
      expect(panel.bottom, lessThanOrEqualTo(540));
      expect(t.getRect(fold).top, greaterThanOrEqualTo(0));
      expect(t.getRect(find.text('48.0 GB')).bottom, lessThan(540));
    }

    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t, 20);
    allSeen();

    // And again after a walk up the page.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 20);
    expect(onLine(), isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 20);
    expect(onLine(), isTrue);
    allSeen();
    await _close(t);
  });

  testWidgets('BUG-442: a film watched again goes on from its place', (
    t,
  ) async {
    final s = await _services(
      progress: [
        Progress(
          itemId: 'm-arrival',
          positionMs: 5025000,
          durationMs: 116 * 60000,
          updatedAt: _now.subtract(const Duration(minutes: 5)),
          watched: true,
        ),
      ],
    );
    await _open(t, s, 'Arrival');
    expect(find.text('Resume 1:23:45'), findsOneWidget);
  });

  testWidgets('without details the extra rows are hidden', (t) async {
    final s = await _services();
    await _open(t, s, 'Plain Film');
    expect(find.byKey(const ValueKey('detail-ratings')), findsNothing);
    expect(find.byType(TechBadge), findsNothing);
    expect(find.byKey(const ValueKey('detail-trailer')), findsNothing);
    expect(find.text('Cast & Crew'), findsNothing);
    expect(find.text('Extras'), findsNothing);
    expect(find.byKey(const ValueKey('detail-title')), findsOneWidget);
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('detail-tech')),
      300,
      scrollable: find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settle(t, 4);
    await showClearOfBar(t, find.byKey(const ValueKey('detail-tech-fold')));
    await t.tap(find.byKey(const ValueKey('detail-tech-fold')));
    await settle(t, 4);
    expect(find.text('/media/Movies/plain.avi'), findsOneWidget);
    await _close(t);
  });

  testWidgets('Play with two versions opens the version picker', (t) async {
    final s = await _services(details: {'m-arrival': _arrivalDetails});
    await _open(t, s, 'Arrival');
    await t.tap(find.byKey(detailPlayKey));
    await settle(t, 6);
    expect(find.text('Choose a version'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('version-v-hd')));
    await settle(t, 6);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.uri, _hd);
    await _close(t);
  });

  testWidgets('the badges follow the default version', (t) async {
    final s = await _services();
    await _open(t, s, 'Arrival');
    expect(find.text('Dolby Vision'), findsWidgets);
    await t.tap(find.byKey(detailPlayKey));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('version-default-v-hd')));
    await settle(t, 6);
    await t.tap(find.text('Cancel'));
    await settle(t, 6);
    expect(find.text('Dolby Vision'), findsNothing);
    expect(find.text('1080p'), findsWidgets);
    await _close(t);
  });

  testWidgets('demo collection row opens the other film', (t) async {
    final s = await demoServices();
    setSurface(t, const Size(1280, 800));
    await t.pumpWidget(testApp(s, section: Section.movies));
    await settle(t, 10);
    await t.tap(find.text('Harbor Lights').first);
    await settle(t, 10);
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('detail-collection')),
      300,
      scrollable: find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settle(t, 4);
    expect(find.text('Part of Coastal Tales'), findsOneWidget);
    final other = find.descendant(
      of: find.byKey(const ValueKey('detail-collection')),
      matching: find.text('Low Tide'),
    );
    // A long press is for the menu of the library, on the name too.
    await t.longPress(other);
    await settle(t, 6);
    expect(find.byKey(const ValueKey('item-menu-markWatched')), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t, 6);
    expect(find.byKey(const ValueKey('item-menu-markWatched')), findsNothing);
    await t.tap(other);
    await settle(t, 10);
    expect(
      t.widget<Text>(find.byKey(const ValueKey('detail-title'))).data,
      'Low Tide',
    );
    await _close(t);
  });

  // LIB-034: the same file on the server and on a share is one version. The
  // technical info names both places, and either one can be pressed.
  testWidgets('a file in two places plays without a question, and from the '
      'place that is pressed', (t) async {
    const file = '/media/Movies/Two Places.mkv';
    final film = LibraryItem(
      id: 'm-two',
      kind: ItemKind.movie,
      title: 'Two Places',
      year: 2020,
      filePath: file,
      durationMs: 100 * 60000,
      addedAt: _now,
    );
    final engines = <FakePlayerEngine>[];
    final lib = FakeLibrary.items(
      [film],
      versions: {
        'm-two': const [
          MediaVersion(
            id: '7',
            label: '1080p',
            filePath: file,
            ways: [
              MediaWay(id: '7', sourceName: 'Home server', filePath: file),
              MediaWay(
                id: '3',
                sourceName: 'NAS share',
                filePath: 'smb://nas/Two Places.mkv',
                streamUri: 'http://127.0.0.1:1/x/3/Two%20Places.mkv',
              ),
            ],
          ),
        ],
      },
    );
    final s = AppServices(
      library: lib,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) {
        final e = FakePlayerEngine();
        engines.add(e);
        return e;
      },
      clock: () => _now,
    );
    await s.init();
    await _open(t, s, 'Two Places');
    await t.tap(find.byKey(detailPlayKey));
    await settle(t, 10);
    expect(find.byKey(const ValueKey('version-7')), findsNothing);
    expect(find.byType(PlayerScreen), findsOneWidget);
    Navigator.of(t.element(find.byType(PlayerScreen))).pop();
    await settle(t, 10);

    final fold = find.byKey(const ValueKey('detail-tech-fold'));
    await t.scrollUntilVisible(
      fold,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(fold);
    await settle(t, 10);
    expect(find.text('Home server'), findsOneWidget);
    final way = find.byKey(const ValueKey('way-3'));
    await t.ensureVisible(way);
    await settle(t, 4);
    await t.tap(way);
    await settle(t, 10);
    final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.uri, 'http://127.0.0.1:1/x/3/Two%20Places.mkv');
    await _close(t);
  });
}
