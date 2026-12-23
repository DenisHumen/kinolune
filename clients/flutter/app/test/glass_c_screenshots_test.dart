// SPDX-License-Identifier: MPL-2.0
//
// Glass and light, variant C (DSN-053): Home, the page of a film, the
// player with its controls and Settings on a phone (390×844), a computer
// (1440×900) and a TV (1920×1080 pixels), and film strips of two motions:
// a film opening out of its poster, the player's controls appearing. The
// library is the demo one with the open films. The images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set. Refraction needs Impeller:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test --enable-impeller test/glass_c_screenshots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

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
    show PaAmbientLight, PaAmbientMode, PaLiquidGlass, PaSpectralShader;
import 'package:pa_player/pa_player.dart'
    show MediaTrack, PlaybackChapter, PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double)>[
  ('phone', FormFactor.phone, Size(390, 844), 2),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1),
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
    await PaSpectralShader.preload();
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
