// SPDX-License-Identifier: MPL-2.0
//
// Glass and light (DSN-053): Home with a grey and a colourful film, the page
// of a film and of a show, the player with its controls, Movies, Search and
// Settings on a phone (390×844), a tablet, a computer (1440×900) and a TV
// (1920×1080 pixels), and film strips of the motions: a film opening out of
// its poster, the player's controls appearing, the bars stepping back. The
// library is the demo one with the open films. The images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set, without it only the walk through
// the screens is checked. Refraction needs Impeller:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test --enable-impeller test/glass_screenshots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaAmbientLight,
        PaAmbientMode,
        PaLiquidGlass,
        PaPerformanceProfile,
        PaRoomField,
        PaRoomShader,
        PaSpectral;
import 'package:pa_player/pa_player.dart'
    show MediaTrack, PlaybackChapter, PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double)>[
  ('phone', FormFactor.phone, Size(390, 844), 2),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1),
  ('tablet', FormFactor.phone, Size(834, 1112), 1.5),
  ('tv', FormFactor.tv, Size(960, 540), 2),
];

/// The film every picture is about.
const _film = 'Tears of Steel';

/// The frame that "plays" in the player.
class _FrameEngine extends FakePlayerEngine {
  _FrameEngine() : super(loadedDuration: const Duration(minutes: 12)) {
    openChapters = const [
      PlaybackChapter(start: Duration.zero, title: 'The bridge'),
      PlaybackChapter(start: Duration(minutes: 2), title: 'Forty years on'),
      PlaybackChapter(start: Duration(minutes: 6), title: 'The old church'),
      PlaybackChapter(start: Duration(minutes: 9), title: 'Memory'),
    ];
    openAudioTracks = const [
      MediaTrack(id: '1', language: 'eng', channels: 6, isDefault: true),
    ];
    embeddedSubtitles = const [MediaTrack(id: '3', language: 'eng')];
  }

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      SizedBox.expand(
        child: Image.asset(
          'assets/demo-films/tears-of-steel-backdrop.jpg',
          fit: BoxFit.cover,
        ),
      );
}

Future<AppServices> _services() => demoServices(
  library: FakeLibrary.demo(scanStepDelay: Duration.zero, openFilms: true),
  engineFactory: ({bool video = true}) => _FrameEngine(),
);

/// One frame as it is now, without letting time pass.
Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  if (dir.isEmpty) return;
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final ui.Image image = await boundary.toImage(
      pixelRatio: t.view.devicePixelRatio,
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  final file = File('$dir/$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!);
}

/// Real time for decoders and colour measures, a few rounds.
Future<void> _load(WidgetTester t) async {
  await precacheScreen(t);
  for (var i = 0; i < 6; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
    await settle(t, 3);
  }
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

Finder _poster() => find
    .byWidgetPredicate((w) => w is PosterCard && w.item.title == _film)
    .hitTestable();

Future<void> _openFilm(WidgetTester t) async {
  await t.ensureVisible(
    find
        .byWidgetPredicate((w) => w is PosterCard && w.item.title == _film)
        .first,
  );
  await settle(t, 6);
  await t.tap(_poster().first);
}

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await PaLiquidGlass.preload();
    await PaSpectral.preload();
    await PaRoomShader.preload();
    // The light is worked out in the test's own isolate.
    PaRoomField.synchronous = true;
  });
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    resetImageCache();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  /// Real soft shadows: the test renderer draws them as hard shapes.
  void film(String name, Future<void> Function(WidgetTester t) body) =>
      testWidgets(name, (t) async {
        debugDisableShadows = false;
        try {
          await body(t);
        } finally {
          debugDisableShadows = true;
        }
      });

  for (final (name, ff, size, dpr) in _targets) {
    final tv = ff == FormFactor.tv;

    film('home, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(testApp(await _services(), formFactor: ff));
      await settle(t, 20);
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown);
      await _load(t);
      await _frame(t, 'home-$name');
      // Scrolled: the bars step back.
      if (!tv) {
        await t.drag(
          pageScrollables().first,
          Offset(0, -size.height * .55),
          warnIfMissed: false,
        );
        await settle(t, 12);
        await _load(t);
        await _frame(t, 'home-scrolled-$name');
      } else {
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 12);
        await _load(t);
        await _frame(t, 'home-row-$name');
      }
      await _done(t);
    });

    if (!tv) {
      film('home of a colourful film, $name', (t) async {
        setSurface(t, size, dpr: dpr);
        await t.pumpWidget(testApp(await _services(), formFactor: ff));
        await settle(t, 20);
        final poster = find.byWidgetPredicate(
          (w) => w is PosterCard && w.item.title == 'Cosmos Laundromat',
        );
        await t.scrollUntilVisible(
          poster,
          200,
          scrollable: pageScrollables().first,
        );
        await Scrollable.ensureVisible(poster.evaluate().first, alignment: .5);
        await settle(t, 6);
        if (ff == FormFactor.desktop) {
          // The film under the pointer is the lamp. The drag above was a
          // finger; the pointer chooses.
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.alwaysTraditional;
          final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: Offset.zero);
          await mouse.moveTo(t.getCenter(poster.first));
          await settle(t, 6);
          await _load(t);
          await mouse.moveTo(const Offset(1430, 500));
          t.state<ScrollableState>(pageScrollables().first).position.jumpTo(0);
          await settle(t, 6);
          await _load(t);
          await _frame(t, 'home-colour-$name');
          await mouse.removePointer();
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        } else {
          await t.tap(poster.first);
          await settle(t, 20);
          await _load(t);
          await _frame(t, 'film-colour-$name');
        }
        await _done(t);
      });
    }

    film('movies, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
      await _load(t);
      await _frame(t, 'movies-$name');
      await _done(t);
    });

    film('show, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.shows),
      );
      await settle(t, 20);
      await t.tap(find.byType(PosterCard).hitTestable().first);
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'show-$name');
      await _done(t);
    });

    for (final s in [Section.search, Section.music]) {
      film('${s.name}, $name', (t) async {
        setSurface(t, size, dpr: dpr);
        await t.pumpWidget(
          testApp(await _services(), formFactor: ff, section: s),
        );
        await settle(t, 20);
        await _load(t);
        await _frame(t, '${s.name}-$name');
        await _done(t);
      });
    }

    film('film and player, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      await _load(t);
      await _openFilm(t);
      await settle(t, 20);
      expect(find.byType(MovieDetailScreen), findsOneWidget);
      await _load(t);
      await _frame(t, 'film-$name');
      await t.tap(find.byKey(detailPlayKey));
      await settle(t, 8);
      await _load(t);
      expect(find.byType(PlayerScreen), findsOneWidget);
      final osd = t.state<State>(find.byType(PlayerScreen)) as dynamic;
      osd.osd.show(); // ignore: avoid_dynamic_calls
      await settle(t, 14);
      await _frame(t, 'player-$name');
      await _done(t);
    });

    film('settings, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.settings),
      );
      await settle(t, 20);
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
      await _load(t);
      await _frame(t, 'settings-$name');
      await _done(t);
    });
  }

  for (final (name, ff, size, dpr) in _targets) {
    if (name == 'tablet') continue;
    film('strip: a film opens from its poster, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      await _load(t);
      // Once for the pictures, then for the camera.
      await _openFilm(t);
      await settle(t, 10);
      await _load(t);
      t.state<NavigatorState>(find.byType(Navigator).last).pop();
      await settle(t, 14);
      await t.tap(_poster().first);
      await t.pump();
      for (var i = 0; i < 10; i++) {
        await _frame(t, 'strip-open-$name/${i.toString().padLeft(2, '0')}');
        await t.pump(const Duration(milliseconds: 45));
      }
      await _done(t);
    });

    film('strip: the controls appear, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      await _openFilm(t);
      await settle(t, 14);
      await t.tap(find.byKey(detailPlayKey));
      await settle(t, 8);
      await _load(t);
      // Out of sight after 4 s, back with a touch, a mouse or a key.
      final osd = t.state<State>(find.byType(PlayerScreen)) as dynamic;
      osd.osd.hide(); // ignore: avoid_dynamic_calls
      await settle(t, 10);
      osd.osd.show(); // ignore: avoid_dynamic_calls
      await t.pump();
      for (var i = 0; i < 10; i++) {
        await _frame(t, 'strip-osd-$name/${i.toString().padLeft(2, '0')}');
        await t.pump(const Duration(milliseconds: 40));
      }
      await _done(t);
    });
  }

  // The quiet version: «Reduce transparency» (weak devices draw the same).
  for (final (name, ff, size, dpr) in _targets) {
    film('quiet, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final services = await _services();
      await services.setReduceTransparencyMode(ReduceTransparencyMode.on);
      await t.pumpWidget(testApp(services, formFactor: ff));
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'quiet-home-$name');
      await _done(t);
    });
  }

  // The states met at once beside the plain pages: results of a search, a
  // weak device, high contrast, a menu and a sheet over a bright picture.
  for (final (name, ff, size, dpr) in _targets) {
    final tv = ff == FormFactor.tv;
    film('search with results, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.search),
      );
      await settle(t, 20);
      await t.enterText(find.byType(TextField).hitTestable().first, 'the');
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'search-results-$name');
      await _done(t);
    });

    film('weak device, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(
          await _services(),
          formFactor: ff,
          performance: PaPerformanceProfile.reduced,
        ),
      );
      await settle(t, 20);
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
      await _load(t);
      await _frame(t, 'weak-home-$name');
      await _done(t);
    });

    film('high contrast, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(highContrast: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      // As in the app: this one turns the light of the page off.
      PaAmbientLight.forceMode = null;
      await t.pumpWidget(testApp(await _services(), formFactor: ff));
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'contrast-home-$name');
      await _done(t);
    });

    film('the menu of a film with a bright picture, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await _services(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      final bright = find.byWidgetPredicate(
        (w) => w is PosterCard && w.item.title == 'Big Buck Bunny',
      );
      await t.ensureVisible(bright.first);
      await settle(t, 6);
      await t.tap(bright.hitTestable().first);
      await settle(t, 20);
      await _load(t);
      await t.tap(find.byKey(const ValueKey('detail-more')));
      await settle(t, 14);
      await _frame(t, 'menu-$name');
      await _done(t);
    });
  }

  film('the sheet of filters, phone', (t) async {
    setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(
      testApp(
        await _services(),
        formFactor: FormFactor.phone,
        section: Section.movies,
      ),
    );
    await settle(t, 20);
    await _load(t);
    await t.tap(find.byKey(const ValueKey('library-options')).hitTestable());
    await settle(t, 14);
    await _frame(t, 'sheet-phone');
    await _done(t);
  });

  // The bar at its tightest, with the real lens: the drops stand apart.
  for (final width in const [600.0, 700.0]) {
    film('a narrow bar in Russian, ${width.round()}', (t) async {
      setSurface(t, Size(width, 700), dpr: 2);
      final services = await _services();
      services.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(services, formFactor: FormFactor.phone));
      await settle(t, 20);
      await _load(t);
      await _frame(t, 'narrow-ru-${width.round()}');
      await _done(t);
    });
  }

  film('strip: the lens goes to Search, phone', (t) async {
    setSurface(t, const Size(390, 844), dpr: 2);
    await t.pumpWidget(
      testApp(await _services(), formFactor: FormFactor.phone),
    );
    await settle(t, 20);
    await _load(t);
    await t.tap(find.byKey(const ValueKey('nav-tab-3')));
    await t.pump();
    for (var i = 0; i < 10; i++) {
      await _frame(t, 'strip-nav-phone/${i.toString().padLeft(2, '0')}');
      await t.pump(const Duration(milliseconds: 40));
    }
    await _done(t);
  });

  film('strip: the bar steps back, desktop', (t) async {
    setSurface(t, const Size(1440, 900));
    await t.pumpWidget(testApp(await _services()));
    await settle(t, 20);
    await _load(t);
    final drag = await t.startGesture(const Offset(720, 700));
    await drag.moveBy(const Offset(0, -30));
    await drag.moveBy(const Offset(0, -260));
    await t.pump();
    for (var i = 0; i < 10; i++) {
      await _frame(t, 'strip-bar-desktop/${i.toString().padLeft(2, '0')}');
      await t.pump(const Duration(milliseconds: 60));
    }
    await drag.up();
    await settle(t, 4);
    await _done(t);
  });
}
