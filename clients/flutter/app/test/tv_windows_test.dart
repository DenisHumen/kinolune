// SPDX-License-Identifier: MPL-2.0
//
// Windows and the menu of a card on a TV (DSN-073, docs/design/tv-mode.md
// 10.12): where the remote starts, what fits at 130 % in ru and uk, what
// stays lit. With KINOLUNE_SCREENSHOTS_DIR set
// the pages are saved there.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:kinolune/widgets/k_window.dart';
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<void> _pump(
  WidgetTester t,
  Widget page, {
  String locale = 'ru',
  double interfaceSize = 1,
}) async {
  setSurface(t, const Size(1920, 1080));
  await t.pumpWidget(
    RepaintBoundary(
      key: screenshotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(locale),
        localizationsDelegates: kLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: buildKinoluneTheme(FormFactor.tv),
        builder: (context, child) => TvModeScale(
          enabled: true,
          interfaceSize: interfaceSize,
          child: FormFactorScope(formFactor: FormFactor.tv, child: child!),
        ),
        home: Scaffold(body: page),
      ),
    ),
  );
  await settle(t, 4);
}

String? _focusedKey() {
  String? key;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
    if (e.widget.key case final ValueKey<String> k) key = k.value;
    return key == null;
  });
  return key;
}

Widget _opener(void Function(BuildContext) open) => Center(
  child: Builder(
    builder: (context) =>
        KButton(autofocus: true, label: 'open', onPressed: () => open(context)),
  ),
);

void main() {
  setUpAll(loadAppFonts);

  for (final locale in ['ru', 'uk']) {
    for (final size in [1.0, 1.3]) {
      testWidgets('a question fits, $locale at $size', (t) async {
        final l = lookupAppLocalizations(Locale(locale));
        await _pump(
          t,
          _opener(
            (c) => confirmDestructive(
              c,
              title: l.libraryDeleteTitle('Nocturne Avenue'),
              message: l.profilesJustWatchNoPin,
              confirmLabel: l.libraryDeleteAction,
            ),
          ),
          locale: locale,
          interfaceSize: size,
        );
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await settle(t, 8);
        expect(t.takeException(), isNull);
        expect(_focusedKey(), 'long-press-menu-confirm-cancel');
        final window = t.getRect(
          find
              .descendant(
                of: find.byType(Dialog),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(window.width, closeTo(880 * size, 1));
        expect(window.top, greaterThanOrEqualTo(0));
        expect(window.bottom, lessThanOrEqualTo(1080));
        await capture(t, 'tv-window-$locale-$size');
      });
    }
  }

  testWidgets('an action that cannot be undone never has the first focus', (
    t,
  ) async {
    await _pump(
      t,
      _opener(
        (c) => showKDialog<void>(
          context: c,
          builder: (_) => KWindow(
            title: 'q',
            actions: [
              KButton(key: const ValueKey('no'), label: 'no', onPressed: () {}),
              KButton(
                key: const ValueKey('yes'),
                autofocus: true,
                destructive: true,
                label: 'yes',
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t, 8);
    expect(_focusedKey(), 'no');
  });

  testWidgets('a harmless action that asks for the first focus gets it', (
    t,
  ) async {
    await _pump(
      t,
      _opener(
        (c) => showKDialog<void>(
          context: c,
          builder: (_) => KWindow(
            title: 'q',
            actions: [
              KButton(label: 'cancel', onPressed: () {}),
              KButton(
                key: const ValueKey('again'),
                autofocus: true,
                label: 'again',
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t, 8);
    expect(_focusedKey(), 'again');
  });

  for (final (side, at) in [
    ('left', Alignment.centerLeft),
    ('right', Alignment.centerRight),
  ]) {
    testWidgets('the menu of a card at the $side stands beside it', (t) async {
      const card = ValueKey('card');
      await _pump(
        t,
        interfaceSize: 1.3,
        Align(
          alignment: at,
          child: SizedBox(
            width: 140,
            height: 210,
            child: Builder(
              builder: (context) => KFocusable(
                key: card,
                autofocus: true,
                semanticLabel: 'card',
                onActivate: () {},
                onContextMenu: (o) => showLongPressMenu<int>(
                  context,
                  label: 'menu',
                  origin: o,
                  preview: const SizedBox(),
                  quick: const [
                    LongPressMenuAction(
                      value: 0,
                      key: ValueKey('first'),
                      icon: Icons.play_arrow_rounded,
                      label: 'Продолжить просмотр',
                    ),
                  ],
                  sections: const [
                    [
                      LongPressMenuAction(
                        value: 1,
                        key: ValueKey('second'),
                        icon: Icons.delete_rounded,
                        label: 'Удалить с диска сервера',
                        destructive: true,
                      ),
                    ],
                  ],
                ),
                builder: (_, _) => const ColoredBox(color: Colors.teal),
              ),
            ),
          ),
        ),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await settle(t, 8);
      expect(t.takeException(), isNull);
      expect(_focusedKey(), 'first');
      final box = t.getRect(find.byKey(card));
      final first = t.getRect(find.byKey(const ValueKey('first')));
      expect(
        first.left > box.right || first.right < box.left,
        isTrue,
        reason: '$first over $box',
      );
      expect(
        (Offset.zero & const Size(1920, 1080)).contains(first.center),
        isTrue,
      );
      await capture(t, 'tv-card-menu-$side');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(t, 8);
      expect(find.byKey(const ValueKey('first')), findsNothing);
      expect(_focusedKey(), 'card');
    });
  }
}
