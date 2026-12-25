// SPDX-License-Identifier: MPL-2.0
//
// BUG-063: on TV a source form opens with focus on its first field (the
// first remote press types there, not on the title's «Back» arrow), rows of
// the «Add source» sheet in focus get the focus ring and the form's
// buttons in focus are drawn as the page buttons (white fill, dark label,
// ring). Off TV nothing changes.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_jellyfin.dart';
import 'support/test_app.dart';

const _size = Size(960, 540);

Future<AppServices> _open(
  WidgetTester t, {
  FormFactor formFactor = FormFactor.tv,
  SourceType? type,
}) async {
  setSurface(t, _size, dpr: 2);
  final services = await demoServices(
    jellyfin: FakeJellyfinLink(),
    discovery: demoDiscovery,
  );
  await services.setLocale(const Locale('en'));
  await t.pumpWidget(
    testApp(services, formFactor: formFactor, section: Section.settings),
  );
  await settle(t, 10);
  showAddSourceDialog(t.element(find.byType(SettingsScreen)), type: type);
  await settle(t, 10);
  return services;
}

Future<void> _done(WidgetTester t, AppServices services) async {
  services.music.pause();
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The focus node of the text field under [key].
FocusNode _field(WidgetTester t, String key) => t
    .widget<EditableText>(
      find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(EditableText),
      ),
    )
    .focusNode;

/// Whether the focused element is inside [finder].
bool _focusIn(WidgetTester t, Finder finder) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  final target = t.element(finder);
  var inside = false;
  (ctx as Element).visitAncestorElements((e) {
    if (e == target) inside = true;
    return !inside;
  });
  return inside || ctx == target;
}

/// The white plate of a row or a button the remote is on (DSN-054).
Finder _whitePlate(Finder row) => find.descendant(
  of: row,
  matching: find.byWidgetPredicate(
    (w) =>
        w is AnimatedContainer &&
        w.decoration is BoxDecoration &&
        (w.decoration! as BoxDecoration).color == KColors.focusFill,
  ),
);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('TV: the WebDAV form opens with focus on the address', (t) async {
    final services = await _open(t, type: SourceType.webdav);
    expect(_field(t, 'source-url').hasPrimaryFocus, isTrue);
    await _done(t, services);
  });

  testWidgets('TV: the Jellyfin form opens with focus on the address', (
    t,
  ) async {
    final services = await _open(t, type: SourceType.jellyfin);
    expect(_field(t, 'jellyfin-address').hasPrimaryFocus, isTrue);
    await _done(t, services);
  });

  testWidgets('TV: D-pad in the sheet rings the row, OK opens the form '
      'focused on its first field', (t) async {
    final services = await _open(t);
    // Nothing focused in the sheet yet: Down brings focus into it.
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    final first = FocusManager.instance.primaryFocus;
    expect(first?.context, isNotNull);
    // Walk down to WebDAV with the remote.
    final network = find.byKey(const ValueKey('source-place-network'));
    for (var i = 0; i < 30 && !_focusIn(t, network); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
    }
    expect(_focusIn(t, network), isTrue, reason: 'the place not reached');
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 6);
    final webdav = find.byKey(const ValueKey('source-kind-webdav'));
    for (var i = 0; i < 30 && !_focusIn(t, webdav); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
    }
    expect(_focusIn(t, webdav), isTrue, reason: 'WebDAV not reached');
    expect(_whitePlate(webdav), findsOneWidget);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 6);
    expect(find.byKey(const ValueKey('source-url')), findsOneWidget);
    expect(_field(t, 'source-url').hasPrimaryFocus, isTrue);
    await _done(t, services);
  });

  testWidgets('TV: the submit button in focus is white', (t) async {
    final services = await _open(t, type: SourceType.webdav);
    final submit = find.byKey(const ValueKey('source-submit'));
    // Down to the buttons row, then Right along it.
    for (var i = 0; i < 40 && !_focusIn(t, submit); i++) {
      final before = FocusManager.instance.primaryFocus;
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      if (identical(FocusManager.instance.primaryFocus, before)) {
        await pressKey(t, LogicalKeyboardKey.arrowRight);
      }
    }
    expect(
      _focusIn(t, submit),
      isTrue,
      reason: 'submit not reached: ${FocusManager.instance.primaryFocus}',
    );
    await settle(t, 4);
    expect(_whitePlate(submit), findsOneWidget);
    await _done(t, services);
  });

  testWidgets('desktop: the form does not take focus by itself', (t) async {
    final services = await _open(
      t,
      formFactor: FormFactor.desktop,
      type: SourceType.webdav,
    );
    expect(_field(t, 'source-url').hasFocus, isFalse);
    await _done(t, services);
  });
}
