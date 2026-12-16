// SPDX-License-Identifier: MPL-2.0
// DSN-047: the panels of «О канале» stand in columns that fill the page.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/twitch/channel/channel_links.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final _panels = [
  for (var i = 0; i < 7; i++)
    ChannelPanel(
      id: '$i',
      title: i.isEven ? 'Панель $i' : null,
      link: ChannelLink.parse('https://shop$i.example.com/x'),
      body: i == 2
          ? const [
              PanelBlock.paragraph([
                PanelRun.text(
                  'Правила чата, расписание и всё, что стример рассказывает '
                  'о себе под эфиром.',
                ),
              ]),
            ]
          : const [],
    ),
];

void main() {
  setUpAll(loadAppFonts);
  for (final (width, columns) in [(390.0, 1), (820.0, 2), (1400.0, 4)]) {
    testWidgets('$width wide: $columns columns', (t) async {
      setSurface(t, Size(width, 900));
      final form = width < 600 ? FormFactor.phone : FormFactor.desktop;
      await t.pumpWidget(
        RepaintBoundary(
          key: screenshotKey,
          child: FormFactorScope(
            formFactor: form,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildKinoluneTheme(form),
              locale: const Locale('ru'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: kLocalizationsDelegates,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: ChannelPanelGrid(panels: _panels),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final lefts = {
        for (final p in _panels)
          t.getRect(find.byKey(ValueKey('twitch-panel-${p.id}'))).left,
      };
      expect(lefts, hasLength(columns));
      expect(
        t.getRect(find.byKey(const ValueKey('twitch-panel-0'))).left,
        lessThanOrEqualTo(lefts.reduce((a, b) => a < b ? a : b)),
        reason: 'the first panel stands first',
      );
      await capture(t, 'twitch_panels_${width.toInt()}');
    });
  }
}
