// SPDX-License-Identifier: MPL-2.0
//
// BUG-819: the page of a personal library always shows a remote where it is:
// «Add a folder» while it is empty, its first video once it has some.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// The core makes the key of a PIN for a second, and tells of the library
/// before it is given back.
class _SlowKey extends FakePersonalMedia {
  @override
  Future<PersonalLibrary> createLibrary(
    String name, {
    PersonalLock lock = PersonalLock.none,
    String? secret,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final made = await super.createLibrary(name, lock: lock, secret: secret);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return made;
  }
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  bool on(Finder f) {
    final at = FocusManager.instance.primaryFocus?.context;
    final want = f.evaluate().firstOrNull;
    if (at == null || want == null) return false;
    var inside = identical(at, want);
    at.visitAncestorElements((e) {
      inside = inside || identical(e, want);
      return !inside;
    });
    return inside;
  }

  Future<FakePersonalMedia> open(WidgetTester t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final personal = FakePersonalMedia();
    final library = await personal.createLibrary('Beach');
    final s = await demoServices(personal: personal);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.personal),
    );
    await settle(t, 6);
    await t.tap(find.byKey(ValueKey('personal-library-${library.id}')));
    await settle(t, 8);
    expect(
      find.byKey(ValueKey('personal-library-page-${library.id}')),
      findsOneWidget,
    );
    return personal;
  }

  Future<void> fill(WidgetTester t, FakePersonalMedia personal) async {
    final id = (await personal.libraries()).single.id;
    await personal.addFolder(id, 7, 'Beach');
    for (var i = 0; i < 6; i++) {
      personal.addFile(7, 'Beach/day $i.mp4');
    }
    await settle(t, 8);
  }

  final page = find.byWidgetPredicate((w) {
    final k = w.key;
    return k is ValueKey<String> && k.value.startsWith('personal-library-page');
  });
  final add = find.widgetWithText(KButton, l.personalAddFolder);
  final tiles = find.byWidgetPredicate((w) {
    final k = w.key;
    return w is KFocusable &&
        k is ValueKey<String> &&
        k.value.startsWith('personal-video-');
  });

  testWidgets('the first video, when the videos have come', (t) async {
    final personal = await open(t);
    expect(on(add), isTrue, reason: 'an empty library');
    // Somebody looked at the button in the corner first: the focus went back
    // there.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 2);
    expect(on(add), isFalse);
    expect(on(page), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 2);
    expect(on(add), isTrue);
    await fill(t, personal);
    expect(add, findsNothing);
    expect(on(tiles.first), isTrue);
  });

  testWidgets('nothing highlighted at all: the page takes the focus', (
    t,
  ) async {
    final personal = await open(t);
    FocusManager.instance.primaryFocus!.unfocus();
    await settle(t, 2);
    await fill(t, personal);
    expect(on(tiles.first), isTrue);
  });

  testWidgets('the navigator holds the focus after a window', (t) async {
    final personal = await open(t);
    Navigator.of(t.element(page)).focusNode.requestFocus();
    await settle(t, 2);
    expect(on(page), isFalse);
    await fill(t, personal);
    expect(on(tiles.first), isTrue);
  });

  testWidgets('somebody at the menu of the app stays there', (t) async {
    final personal = await open(t);
    for (var i = 0; i < 3; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(t, 2);
    }
    final menu = FocusManager.instance.primaryFocus;
    expect(on(page), isFalse);
    await fill(t, personal);
    expect(FocusManager.instance.primaryFocus, same(menu));
  });

  testWidgets('a library made with a remote, pressed fast', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final personal = FakePersonalMedia();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.personal),
    );
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('personal-create')).first);
    await settle(t, 6);
    await t.enterText(find.byType(EditableText).last, 'Beach');
    await settle(t, 2);
    for (final key in ['personal-lock-none', 'personal-lock-ok']) {
      Focus.of(
        t.element(
          find
              .descendant(
                of: find.byKey(ValueKey(key)),
                matching: find.byType(Text),
              )
              .first,
        ),
      ).requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
    }
    await settle(t, 10);
    expect(page, findsOneWidget);
    expect(on(add), isTrue);
  });

  testWidgets('a library with a PIN made with a remote', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final personal = _SlowKey();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.personal),
    );
    await settle(t, 6);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t, 6);
    await t.enterText(find.byType(EditableText).last, 'Beach');
    await settle(t, 2);
    Focus.of(
      t.element(
        find
            .descendant(
              of: find.byKey(const ValueKey('personal-lock-ok')),
              matching: find.byType(Text),
            )
            .first,
      ),
    ).requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t, 6);
    for (var i = 0; i < 2; i++) {
      expect(
        find.byKey(const ValueKey('pin-dots')),
        findsOneWidget,
        reason: 'question $i',
      );
      for (final key in [
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.select,
      ]) {
        await t.sendKeyEvent(key);
        await t.pump(const Duration(milliseconds: 30));
      }
      await settle(t, 6);
    }
    await settle(t, 40);
    expect(page, findsOneWidget);
    final now = FocusManager.instance.primaryFocus;
    debugPrint('NOW $now ${now?.ancestors.take(6).toList()}');
    expect(on(add), isTrue);
  });
}
