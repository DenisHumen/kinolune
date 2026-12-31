// SPDX-License-Identifier: MPL-2.0
//
// BUG-450: the forms of the sources on a phone — the keyboard that goes
// away, its «Next» key, the page of Plex.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_jellyfin.dart';
import 'support/fake_plex.dart';
import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

Future<void> _open(WidgetTester t, AppServices services, String kind) async {
  setSurface(t, const Size(402, 874), dpr: 3);
  await t.pumpWidget(
    testApp(services, section: Section.settings, formFactor: FormFactor.phone),
  );
  await settle(t);
  t
      .state<NavigatorState>(find.byType(Navigator).last)
      .push(MaterialPageRoute<void>(builder: (_) => const SourcesScreen()));
  await settle(t, 8);
  await t.tap(find.byKey(const ValueKey('sources-add')).first);
  await settle(t, 8);
  await t.tap(find.byKey(const ValueKey('source-place-server')));
  await settle(t, 8);
  await t.tap(find.text(kind));
  await settle(t, 8);
}

/// The keyboard over [bottom] points of the screen; the spring that puts it
/// away on an iPhone swings below zero.
void _keyboard(WidgetTester t, double bottom) {
  addTearDown(t.view.resetViewInsets);
  t.view.viewInsets = FakeViewPadding(bottom: bottom * 3);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a keyboard that swings below the screen breaks no form', (
    t,
  ) async {
    await _open(
      t,
      await demoServices(jellyfin: FakeJellyfinLink()),
      _en.sourcesTypeJellyfin,
    );
    _keyboard(t, 330);
    await settle(t, 3);
    for (final below in [-3.0, 0.0]) {
      _keyboard(t, below);
      await t.pump(const Duration(milliseconds: 16));
      expect(t.takeException(), isNull);
    }
    expect(find.byKey(const ValueKey('jellyfin-address')), findsOneWidget);
    expect(find.byType(AddSourceDialog), findsOneWidget);
  });

  testWidgets('«Next» goes from field to field, the last one signs in', (
    t,
  ) async {
    final link = FakeJellyfinLink();
    await _open(t, await demoServices(jellyfin: link), _en.sourcesTypeJellyfin);
    bool typing(String key) => t
        .widget<EditableText>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(EditableText),
          ),
        )
        .focusNode
        .hasFocus;

    await t.enterText(
      find.byKey(const ValueKey('jellyfin-address')),
      '192.0.2.7:8096',
    );
    await t.testTextInput.receiveAction(TextInputAction.next);
    await settle(t, 3);
    // Over the switch between the password and Quick Connect.
    expect(typing('jellyfin-user'), isTrue);
    await t.enterText(find.byKey(const ValueKey('jellyfin-user')), 'ann');
    await t.testTextInput.receiveAction(TextInputAction.next);
    await settle(t, 3);
    expect(typing('jellyfin-password'), isTrue);
    await t.enterText(
      find.byKey(const ValueKey('jellyfin-password')),
      'secret',
    );
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t, 12);
    expect(link.calls, hasLength(1));
    expect(find.byType(AddSourceDialog), findsNothing);
  });

  testWidgets('the page that asks for the Plex code opens from here', (
    t,
  ) async {
    final opened = <Uri>[];
    final before = openExternalLink;
    openExternalLink = (url) async {
      opened.add(url);
      return true;
    };
    addTearDown(() => openExternalLink = before);
    await _open(
      t,
      await demoServices(plex: FakePlexLink()),
      _en.sourcesTypePlex,
    );
    await t.tap(find.byKey(const ValueKey('plex-open')));
    await settle(t, 2);
    expect(opened.single.host, 'plex.tv');
  });
}
