// SPDX-License-Identifier: MPL-2.0
//
// BUG-448: a dialog closed over a page with a text field does not call the
// keyboard up again on a phone; the remote gets its place back.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/widgets/popup_route_watch.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  setUp(PopupRouteWatch.reset);

  Future<FocusNode> closeDialogOver(WidgetTester t, FormFactor factor) async {
    final field = FocusNode();
    addTearDown(field.dispose);
    await t.pumpWidget(
      FormFactorScope(
        formFactor: factor,
        child: MaterialApp(
          navigatorObservers: [PopupRouteWatch()],
          home: Scaffold(body: TextField(focusNode: field)),
        ),
      ),
    );
    await t.tap(find.byType(TextField));
    await t.pumpAndSettle();
    expect(field.hasFocus, isTrue);
    final page = t.element(find.byType(TextField));
    showDialog<void>(context: page, builder: (_) => const Text('PIN'));
    await t.pumpAndSettle();
    Navigator.of(page).pop();
    await t.pumpAndSettle();
    return field;
  }

  testWidgets(
    'a phone: the field stays let go',
    (t) async {
      final field = await closeDialogOver(t, FormFactor.phone);
      expect(field.hasFocus, isFalse);
      expect(t.testTextInput.isVisible, isFalse);
      // A tap brings it back as ever.
      await t.tap(find.byType(TextField));
      await t.pumpAndSettle();
      expect(field.hasFocus, isTrue);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('a TV: the remote returns to the field', (t) async {
    final field = await closeDialogOver(t, FormFactor.tv);
    expect(field.hasFocus, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a desk: typing goes on', (t) async {
    final field = await closeDialogOver(t, FormFactor.desktop);
    expect(field.hasFocus, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
