// SPDX-License-Identifier: MPL-2.0
//
// SYNC-021 done-when (app): «Приглушать просмотренное» switched on one
// device changes the cards on another device of the profile at once,
// without a restart (two replicas in memory); the last edit wins after
// the devices were out of reach; only the interface settings of the
// whitelist travel, and each profile keeps its own values.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/sync/ui_settings_sync.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/watched_dim.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 12, 11, 12);

final _alpha = LibraryItem(
  id: 'm-alpha',
  kind: ItemKind.movie,
  title: 'Alpha Station',
  year: 2001,
  posterUrl: '${kDemoArtScheme}m-alpha',
  filePath: '/media/Movies/Alpha Station.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 90)),
);

final _watched = Progress(
  itemId: 'm-alpha',
  positionMs: 100 * 60000,
  durationMs: 100 * 60000,
  updatedAt: _now,
  watched: true,
);

Future<AppServices> _device(UiSettingsReplica replica) async {
  final lib = FakeLibrary.items([_alpha], progress: [_watched]);
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: MemoryPreferences(),
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    queries: MemoryLibraryQueries(
      lib,
      supportsFilters: true,
      badgeSource: lib.badges,
    ),
    clock: () => _now,
    uiSettings: replica,
  );
  await s.init();
  return s;
}

Widget _card(AppServices s) => Services(
  services: s,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    theme: buildKinoluneTheme(FormFactor.tv),
    home: FormFactorScope(
      formFactor: FormFactor.tv,
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: PosterCard(
            key: const ValueKey('card'),
            item: _alpha,
            width: 160,
            preview: false,
            onTap: () {},
          ),
        ),
      ),
    ),
  ),
);

/// How much the card's artwork is muted: 0 — full colour.
double _dim(WidgetTester t) {
  // Not the layer of a title out of reach, which is around it (UI-085).
  final f = find.descendant(
    of: find.descendant(
      of: find.byKey(const ValueKey('card')),
      matching: find.byType(WatchedDim),
    ),
    matching: find.byType(WatchedDimLayer),
  );
  expect(
    find.descendant(of: f.first, matching: find.byType(Artwork)),
    findsWidgets,
  );
  return t.widget<WatchedDimLayer>(f.first).amount;
}

void main() {
  testWidgets('«Приглушать просмотренное» switched on the phone changes the '
      'cards on the TV without a restart', (t) async {
    setSurface(t, const Size(800, 600));
    final hub = MemoryUiSettingsHub();
    final phone = await _device(hub.replica('phone'));
    final tv = await _device(hub.replica('tv'));
    await t.pumpWidget(_card(tv));
    await settle(t, 6);
    expect(_dim(t), 1, reason: 'on by default: the watched card is muted');

    await phone.setDimWatched(false);
    await settle(t, 4);
    expect(tv.dimWatched.value, isFalse);
    expect(_dim(t), 0, reason: 'the TV follows the phone at once');
    expect(
      await tv.preferences.read(Preferences.dimWatched),
      'false',
      reason: 'kept on the TV',
    );

    // Back on from the TV: the phone follows.
    await tv.setDimWatched(true);
    await settle(t, 4);
    expect(phone.dimWatched.value, isTrue);
    expect(_dim(t), 1);

    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('out of reach: after reconnecting the last edit wins', (t) async {
    final hub = MemoryUiSettingsHub();
    final phone = await _device(hub.replica('phone'));
    final tv = await _device(hub.replica('tv'));
    hub.connected = false;
    await phone.setDimWatched(false);
    await tv.setHideSpoilers(true);
    await t.pump();
    await tv.setDimWatched(true);
    await phone.setWatchedLast(true);
    await settle(t, 2);
    expect(phone.dimWatched.value, isFalse, reason: 'nothing travels yet');

    hub
      ..connected = true
      ..exchange();
    await settle(t, 4);
    for (final s in [phone, tv]) {
      expect(s.dimWatched.value, isTrue, reason: 'the TV edited it last');
      expect(s.hideSpoilers.value, isTrue);
      expect(s.watchedLast.value, isTrue);
    }
  });

  testWidgets('only interface settings travel, per profile', (t) async {
    final hub = MemoryUiSettingsHub();
    final phone = hub.replica('phone');
    final tv = await _device(hub.replica('tv'));
    expect(
      () => phone.record('default', Preferences.sidebarCollapsed, 'true'),
      throwsArgumentError,
      reason: 'a setting of one device',
    );
    expect(uiSyncedSettingKeys, isNot(contains(Preferences.designPalette)));
    // Another profile's change does not touch the active one here.
    await phone.record('kid', Preferences.hideSpoilers, 'true');
    await settle(t, 2);
    expect(tv.hideSpoilers.value, isFalse);
    await phone.record('default', Preferences.locale, 'uk');
    await settle(t, 2);
    expect(tv.locale.value, const Locale('uk'));
  });
}
