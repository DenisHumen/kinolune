// SPDX-License-Identifier: MPL-2.0
//
// UI-003: the theme comes from the design tokens (`pa_design`, DSN-003) in
// a dark (default) and a light scheme. The dark theme keeps the colours
// the app had before UI-003; the cards are drawn in both schemes as golden
// images, at 100 % and 200 % text size, and no card overflows at 200 % on a
// phone, the desktop and TV. Goldens use the default test font like
// test/home_golden_test.dart. Refresh deliberately:
//   flutter test --update-goldens test/theme_tokens_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/demo_data.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'support/test_app.dart';

const _galleryKey = ValueKey('theme-gallery');

Widget _gallery(FormFactor ff, Brightness brightness, double textScale) {
  final movie = buildDemoLibraryData().movies.first;
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    theme: buildKinoluneTheme(ff, brightness: brightness),
    home: FormFactorScope(
      formFactor: ff,
      child: Builder(
        builder: (context) {
          final d = KDensity.of(context);
          final theme = Theme.of(context);
          return MediaQuery.withClampedTextScaling(
            minScaleFactor: textScale,
            maxScaleFactor: textScale,
            child: Scaffold(
              body: SingleChildScrollView(
                child: RepaintBoundary(
                  key: _galleryKey,
                  child: ColoredBox(
                    color: KColors.bgBase,
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Wrap(
                        spacing: 24,
                        runSpacing: 24,
                        crossAxisAlignment: WrapCrossAlignment.start,
                        children: [
                          PosterCard(
                            item: movie,
                            width: d.posterWidth,
                            reviewMark: false,
                            onTap: () {},
                          ),
                          LandscapeCard(
                            seed: 'continue',
                            imageUrl: '${kDemoArtScheme}continue',
                            width: d.landscapeWidth,
                            title: 'Big Buck Bunny',
                            subtitle: 'осталось 7 мин',
                            badge: 'Фильм',
                            progress: .4,
                            remaining: 'ещё 7 мин',
                            onTap: () {},
                          ),
                          AlbumCard(
                            seed: 'album',
                            title: 'Nocturne Avenue',
                            subtitle: 'Moon Lanterns',
                            width: d.albumWidth,
                            onTap: () {},
                          ),
                          SizedBox(
                            width: 320,
                            child: Card(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Источники',
                                      style: theme.textTheme.titleLarge,
                                    ),
                                    Text(
                                      'Последний скан 5 мин назад',
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    const SizedBox(height: 12),
                                    const Wrap(
                                      spacing: 8,
                                      children: [
                                        Chip(label: Text('4K')),
                                        Chip(label: Text('HDR')),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    const LinearProgressIndicator(value: .6),
                                    TextButton(
                                      onPressed: () {},
                                      child: const Text('Пересканировать'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 320,
                            child: EmptyState(
                              icon: Icons.movie_outlined,
                              title: 'Здесь пока пусто',
                              message: 'Добавьте источник с фильмами.',
                              action: FilledButton(
                                onPressed: () {},
                                child: const Text('Добавить'),
                              ),
                            ),
                          ),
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
}

/// Pumps [app] and fails with every framework error (overflow) it raised.
Future<void> _pumpWithoutErrors(WidgetTester t, Widget app) async {
  final errors = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) => errors.add(d.exceptionAsString());
  try {
    await t.pumpWidget(app);
    await settle(t);
  } finally {
    FlutterError.onError = previous;
  }
  expect(errors, isEmpty);
}

void main() {
  for (final b in Brightness.values) {
    test('a tooltip is a plate of the app, ${b.name} (DSN-054)', () {
      final theme = buildKinoluneTheme(FormFactor.desktop, brightness: b);
      final plate = (theme.tooltipTheme.decoration! as BoxDecoration).color!;
      final ink = theme.tooltipTheme.textStyle!.color!;
      final light = [plate, ink].map((c) => c.computeLuminance()).toList()
        ..sort();
      expect((light[1] + .05) / (light[0] + .05), greaterThan(4.5));
      expect(plate.computeLuminance() < .5, b == Brightness.dark);
    });
  }

  tearDown(() => KColors.use(Brightness.dark));

  test('palette «Оникс», dark, is the default (DSN-036)', () {
    expect(KColors.brightness, Brightness.dark);
    expect(KColors.palette, PaPalette.onyx);
    final c = PaColorScheme.onyx;
    expect(KColors.scheme, c);
    expect(KColors.bgBase, const Color(0xFF08080A));
    expect(KColors.textPrimary, const Color(0xFFF4F4F5));
    expect(KColors.accent, const Color(0xFFF4F4F5));
    expect(KColors.accentSoft, const Color(0xFFC7C7CC));
    // The label on the accent is chosen by contrast: dark on the silver one.
    expect(KColors.onAccent, c.bgBase);
    // Tertiary text: the palette's opaque one (≥ 4.3:1, UI-021).
    expect(KColors.textTertiary, c.textTertiary);
    expect(KColors.textTertiary.a, 1);
    final theme = buildKinoluneTheme(FormFactor.desktop);
    expect(theme.brightness, Brightness.dark);
    // Pages draw the palette background themselves (KBackdrop).
    expect(theme.scaffoldBackgroundColor, Colors.transparent);
    expect(theme.canvasColor, c.bgBase);
    expect(theme.colorScheme.primary, c.accentDefault);
    expect(theme.colorScheme.onPrimary, c.textOnAccent);
    expect(theme.chipTheme.selectedColor, c.focusFill);
    expect(KColors.glass, PaGlassScheme.onyx);
  });

  test('the light theme is derived from the same palette', () {
    final c = PaColorScheme.onyxLight;
    final theme = buildKinoluneTheme(
      FormFactor.phone,
      brightness: Brightness.light,
    );
    expect(theme.brightness, Brightness.light);
    expect(theme.colorScheme.brightness, Brightness.light);
    expect(theme.canvasColor, c.bgBase);
    expect(theme.colorScheme.onSurface, c.textPrimary);
    expect(theme.textTheme.bodyMedium?.color, c.textPrimary);
    expect(theme.textTheme.bodySmall?.color, KColors.captionOf(c));
    KColors.use(Brightness.light);
    expect(KColors.bgBase, c.bgBase);
    expect(KColors.textPrimary, c.textPrimary);
    expect(KColors.focusFill, c.focusFill);
    expect(KColors.accent, c.accentDefault);
    expect(KColors.glass, PaGlassScheme.onyxLight);
    // Over artwork it stays white in both themes.
    expect(KColors.onArt, PaTokens.textOnScrim);
  });

  test('another palette is one assignment', () {
    addTearDown(() => KColors.palette = KColors.defaultPalette);
    // Swapping keeps the brightness.
    KColors.use(Brightness.light);
    KColors.palette = PaPalette.bordeauxGraphite;
    expect(KColors.brightness, Brightness.light);
    expect(KColors.scheme, PaColorScheme.bordeauxGraphiteLight);
  });

  test('every theme uses the Inter font from pa_design', () {
    for (final b in Brightness.values) {
      for (final ff in FormFactor.values) {
        final theme = buildKinoluneTheme(ff, brightness: b);
        expect(theme.textTheme.bodyMedium?.fontFamily, kFontFamily);
        expect(theme.textTheme.bodyMedium?.fontFamilyFallback, kFontFallback);
        // UI-061: the component themes too (they get the raw styles).
        expect(theme.appBarTheme.titleTextStyle?.fontFamily, kFontFamily);
        expect(theme.dialogTheme.titleTextStyle?.fontFamily, kFontFamily);
        expect(
          theme.inputDecorationTheme.hintStyle?.fontFamilyFallback,
          kFontFallback,
        );
      }
    }
  });

  for (final b in Brightness.values) {
    for (final scale in const [1.0, 2.0]) {
      final pct = (scale * 100).round();
      testWidgets('cards in the ${b.name} theme at $pct %', (t) async {
        KColors.use(b);
        setSurface(t, const Size(1280, 1400));
        await _pumpWithoutErrors(t, _gallery(FormFactor.desktop, b, scale));
        await expectLater(
          find.byKey(_galleryKey),
          matchesGoldenFile('goldens/theme_cards_${b.name}_$pct.png'),
        );
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
    // No card breaks at 200 % (TV: its largest system size, 130 %).
    for (final (name, ff, size, scale) in const [
      ('phone', FormFactor.phone, Size(390, 1600), 2.0),
      ('tv', FormFactor.tv, Size(960, 1400), 1.3),
    ]) {
      testWidgets('cards fit on $name in the ${b.name} theme at large text', (
        t,
      ) async {
        KColors.use(b);
        setSurface(t, size);
        await _pumpWithoutErrors(t, _gallery(ff, b, scale));
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
