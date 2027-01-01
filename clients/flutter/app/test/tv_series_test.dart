// SPDX-License-Identifier: MPL-2.0
//
// DSN-067: the page of a show on a TV has three places: the picture of the
// show, the episodes over a still of the one in focus, the shelves. With
// KINOLUNE_SCREENSHOTS_DIR set the frames go there.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/title/tv_series.dart';
import 'package:kinolune/widgets/art_room.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

final _now = DateTime(2026, 11, 20, 12);

LibraryItem _show({
  String? overview = 'A town by the sea and its light.',
  String? backdrop = 'demo:backdrop/show',
}) => LibraryItem(
  id: 'show',
  kind: ItemKind.show,
  title: 'Long Voyage',
  year: 2021,
  filePath: '/media/Long Voyage',
  backdropUrl: backdrop,
  posterUrl: 'demo:poster/show',
  overview: overview,
  addedAt: _now,
  matchConfidence: .97,
);

LibraryItem _ep(int s, int e) => LibraryItem(
  id: 'e-$s-$e',
  kind: ItemKind.episode,
  title: ['Bridge', 'Road', 'Ash', 'Salt', 'Lantern', 'Harbour'][(e - 1) % 6],
  showId: 'show',
  season: s,
  episode: e,
  overview:
      'Story of $s-$e: the bridge is closed for the night, and nobody '
      'in the town wants to say who has the key to it.',
  backdropUrl: 'demo:backdrop/$s-$e',
  filePath: '/media/Long Voyage/S${s}E$e.mkv',
  durationMs: 44 * 60000,
  addedAt: _now,
);

Progress _at(int s, int e, {bool watched = false}) => Progress(
  itemId: 'e-$s-$e',
  positionMs: (watched ? 44 : 26) * 60000,
  durationMs: 44 * 60000,
  updatedAt: _now.subtract(Duration(minutes: 100 - e)),
  watched: watched,
);

Future<AppServices> _open(
  WidgetTester t, {
  int seasons = 3,
  int episodes = 8,
  List<Progress> progress = const [],
  Size size = const Size(960, 540),
  bool hide = false,
  String? backdrop = 'demo:backdrop/show',
}) async {
  setSurface(t, size, dpr: 2);
  final show = _show(backdrop: backdrop);
  final s = await demoServices(
    library: FakeLibrary.items([
      show,
      for (var n = 1; n <= seasons; n++)
        for (var e = 1; e <= episodes; e++) _ep(n, e),
    ], progress: progress),
  );
  await s.setLocale(const Locale('ru'));
  if (hide) await s.setHideSpoilers(true);
  await t.pumpWidget(
    testApp(s, formFactor: FormFactor.tv, section: Section.shows),
  );
  await settle(t);
  Navigator.of(t.element(find.byType(AppShell)), rootNavigator: true)
      .push(
        MaterialPageRoute<void>(builder: (_) => ShowDetailScreen(show: show)),
      )
      .ignore();
  await settle(t, 20);
  return s;
}

Future<void> _press(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await settle(t, 12);
}

Future<void> _close(WidgetTester t) async {
  expect(t.takeException(), isNull);
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

double _stage(WidgetTester t) =>
    t.widget<Opacity>(find.byKey(const ValueKey('tv-series-stage'))).opacity;

Rect _card(WidgetTester t, String id) => t.getRect(
  find
      .descendant(
        of: find.byKey(showEpisodeKey(id)),
        matching: find.byType(ClipRRect),
      )
      .first,
);

String? _on() {
  String? id;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((el) {
    final k = el.widget.key;
    if (k is ValueKey<String> &&
        (k.value.startsWith('show-') || k.value.startsWith('detail-'))) {
      id = k.value;
      return false;
    }
    return true;
  });
  return id;
}

String _line(WidgetTester t) =>
    t.widget<Text>(find.byKey(const ValueKey('tv-series-episode'))).data!;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the show, then its episodes over a still, then the shelves', (
    t,
  ) async {
    await _open(
      t,
      progress: [
        for (var e = 1; e < 3; e++) _at(1, e, watched: true),
        _at(1, 3),
      ],
    );
    // 1. The seasons and the tops of the episodes are in sight.
    expect(_stage(t), 0);
    expect(find.textContaining('3. Ash. Story of 1-3'), findsOneWidget);
    final tab = find.byKey(const ValueKey('show-season-1'));
    expect(t.getRect(tab).bottom, lessThan(540));
    expect(_card(t, 'e-1-3').top, inInclusiveRange(440, 520));
    await capture(t, 'dsn-067-series-1');

    // 2. «Down»: the season, «Down» again: the episode it goes on with.
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_on(), 'show-season-1');
    expect(_stage(t), 1);
    expect(_line(t), '3. Ash · 44 мин · осталось 18 мин');
    final still = _card(t, 'e-1-3');
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_on(), 'show-episode-e-1-3');
    expect(_card(t, 'e-1-3').center.dy, closeTo(still.center.dy, 1));
    expect(still.height, closeTo(tvEpisodeWidth * 9 / 16, 1));
    expect(find.text('3. Ash').hitTestable(), findsWidgets);
    expect(t.getRect(find.text('3. Ash').last).bottom, lessThan(540 - 27));
    await capture(t, 'dsn-067-series-2');

    await _press(t, LogicalKeyboardKey.arrowRight);
    expect(_line(t), '4. Salt · 44 мин');
    // Its story on the card, once the focus has stood.
    await t.pump(const Duration(milliseconds: 1300));
    await settle(t, 4);
    await capture(t, 'dsn-067-series-2-about');

    // Back up: the season, the button, the picture of the show.
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(_on(), 'show-season-1');
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(_stage(t), 0);
    expect(
      t
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(ShowDetailScreen),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .pixels,
      0,
    );
    await _close(t);
  });

  testWidgets('the first screen keeps the picture Home showed', (t) async {
    String? art() => t
        .widget<ArtRoomSource>(
          find.descendant(
            of: find.byType(ShowDetailScreen),
            matching: find.byType(ArtRoomSource),
          ),
        )
        .backdropUrl;
    final started = [_at(2, 2, watched: true), _at(2, 3)];
    // Seasons of the show do not change it.
    await _open(t, progress: started);
    expect(art(), 'demo:backdrop/show');
    await _close(t);
    // Without a picture of the show it is the episode it goes on with.
    await _open(t, progress: started, backdrop: null);
    expect(art(), 'demo:backdrop/2-3');
    await _close(t);
    // One nobody saw tells nothing.
    await _open(t, backdrop: null, hide: true);
    expect(art(), isNull);
    await _close(t);
  });

  testWidgets('a season opens when the focus has stood on its tab', (t) async {
    await _open(t, seasons: 20);
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_on(), 'show-season-1');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byKey(showEpisodeKey('e-1-1')), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 420));
    await settle(t, 12);
    // Only where it stopped, and it stays there.
    expect(_on(), 'show-season-3');
    expect(find.byKey(showEpisodeKey('e-3-1')), findsOneWidget);
    expect(find.byKey(showEpisodeKey('e-1-1')), findsNothing);
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_on(), 'show-episode-e-3-1');
    await _press(t, LogicalKeyboardKey.arrowUp);
    expect(_on(), 'show-season-3');
    for (var i = 0; i < 7; i++) {
      await _press(t, LogicalKeyboardKey.arrowRight);
    }
    final tab = t.getRect(find.byKey(const ValueKey('show-season-10')));
    expect(tab.left, greaterThan(0));
    expect(tab.right, lessThan(960));
    await capture(t, 'dsn-067-series-20');
    await _close(t);
  });

  testWidgets('one season has no tabs: «Down» is an episode', (t) async {
    await _open(t, seasons: 1);
    expect(find.byKey(const ValueKey('show-season-1')), findsNothing);
    expect(_card(t, 'e-1-1').top, inInclusiveRange(410, 450));
    await capture(t, 'dsn-067-series-one');
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(_on(), 'show-episode-e-1-1');
    expect(_stage(t), 1);
    await capture(t, 'dsn-067-series-one-2');
    await _close(t);
  });

  testWidgets('«Do not reveal» hides the still, large and small', (t) async {
    await _open(t, seasons: 1, hide: true);
    expect(find.textContaining('Story of'), findsNothing);
    await _press(t, LogicalKeyboardKey.arrowDown);
    expect(t.widget<TvBlur>(find.byType(TvBlur).last).on, isTrue);
    await t.pump(const Duration(milliseconds: 1300));
    expect(find.textContaining('Story of'), findsNothing);
    await capture(t, 'dsn-067-series-hidden');
    await _close(t);
  });

  for (final (name, size) in const [
    ('115', Size(834, 469)),
    ('130', Size(738, 415)),
  ]) {
    testWidgets('$name %: the episodes stand whole', (t) async {
      await _open(t, size: size, progress: [_at(1, 1)]);
      await capture(t, 'dsn-067-series-1-$name');
      await _press(t, LogicalKeyboardKey.arrowDown);
      await _press(t, LogicalKeyboardKey.arrowDown);
      expect(_on(), 'show-episode-e-1-1');
      expect(_stage(t), 1);
      final tab = t.getRect(find.byKey(const ValueKey('show-season-1')));
      final words = t.getRect(find.byKey(const ValueKey('tv-series-episode')));
      expect(tab.top, greaterThan(words.bottom));
      expect(
        t.getRect(find.text('1. Bridge').last).bottom,
        lessThan(size.height),
      );
      await capture(t, 'dsn-067-series-2-$name');
      await _close(t);
    });
  }

  test('a name that says its number is not numbered twice', () {
    LibraryItem named(String title, int? n) => LibraryItem(
      id: 'x',
      kind: ItemKind.episode,
      title: title,
      episode: n,
      filePath: '/x.mkv',
      addedAt: _now,
    );
    expect(tvEpisodeName(named('Bridge', 5)), '5. Bridge');
    expect(tvEpisodeName(named('Серия 5', 5)), 'Серия 5');
    expect(tvEpisodeName(named('Room 15', 5)), '5. Room 15');
    expect(tvEpisodeName(named('Extra', null)), 'Extra');
  });
}
