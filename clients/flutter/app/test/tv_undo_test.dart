// SPDX-License-Identifier: MPL-2.0
//
// BUG-687: a remote did not come to «Undo» of a message: from the middle of a
// wall «down» is the next row. On a TV the message is only read and its action
// waits for a minute in «Notifications» of the quick menu.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/quick_menu/quick_menu.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:kinolune/widgets/k_message.dart';
import 'package:kinolune/widgets/undo_snack.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<AppServices> _open(WidgetTester t, FormFactor form) async {
  final tv = form == FormFactor.tv;
  setSurface(
    t,
    tv ? const Size(960, 540) : const Size(1280, 800),
    dpr: tv ? 2 : 1,
  );
  final s = await demoServices();
  await t.pumpWidget(testApp(s, formFactor: form, section: Section.movies));
  await settle(t, 8);
  return s;
}

ScaffoldMessengerState _messenger(WidgetTester t) =>
    t.state(find.byType(KMessenger));

/// The answer of the message, once there is one.
List<bool> _remove(WidgetTester t, [String words = 'Playlist deleted']) {
  final answer = <bool>[];
  showUndoSnack(
    _messenger(t),
    message: words,
    undoLabel: 'Undo',
  ).then(answer.add);
  return answer;
}

const _button = ValueKey('snack-undo');
const _message = ValueKey('tv-message');

void main() {
  testWidgets('on a TV the action waits in the quick menu', (t) async {
    final s = await _open(t, FormFactor.tv);
    final answer = _remove(t);
    await settle(t, 4);
    expect(find.byKey(_button), findsNothing);
    expect(find.byKey(_message), findsOneWidget);
    expect(find.text('Playlist deleted'), findsOneWidget);
    expect(find.textContaining('Undo'), findsOneWidget);

    // Read and gone, the offer stays.
    await t.pump(const Duration(seconds: 9));
    await settle(t, 4);
    expect(find.byKey(_message), findsNothing);
    expect(answer, isEmpty);
    await t.pump(const Duration(seconds: 30));
    final kept = s.notices.kept.single;
    await s.notices.open(kept, t.element(find.byType(AppShell)));
    await settle(t, 4);
    expect(answer, [true]);
    expect(s.notices.kept, isEmpty);
  });

  testWidgets('in the menu itself it is only «Undo»', (t) async {
    final s = await _open(t, FormFactor.tv);
    final answer = _remove(t);
    await settle(t, 4);
    await t.pump(const Duration(seconds: 9));
    await settle(t, 4);
    toggleTvQuickMenu(TvRoot.maybeOf(t.element(find.byType(AppShell))));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('tv-quick-notices')));
    await settle(t, 6);
    expect(find.text('Playlist deleted'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await settle(t, 8);
    expect(answer, [true]);
    expect(s.notices.kept, isEmpty);
  });

  testWidgets('nobody came for a minute: it is final', (t) async {
    final s = await _open(t, FormFactor.tv);
    final answer = _remove(t);
    await settle(t, 4);
    await t.pump(kTvActionWaits);
    await settle(t, 4);
    expect(answer, [false]);
    expect(s.notices.kept, isEmpty);
  });

  testWidgets('the next message does not wait behind it', (t) async {
    final s = await _open(t, FormFactor.tv);
    final first = _remove(t, 'One deleted');
    await settle(t, 4);
    final second = _remove(t, 'Two deleted');
    await settle(t, 6);
    expect(first, [false]);
    expect(find.text('Two deleted'), findsOneWidget);
    _messenger(t).showSnackBar(const SnackBar(content: Text('Copied')));
    await settle(t, 6);
    expect(second, [false]);
    expect(find.text('Copied'), findsOneWidget);
    expect(s.notices.kept, isEmpty);
    await t.pump(const Duration(seconds: 5));
    await settle(t, 4);
  });

  testWidgets('a computer keeps the button in the message', (t) async {
    final s = await _open(t, FormFactor.desktop);
    final answer = _remove(t);
    await settle(t, 4);
    expect(s.notices.kept, isEmpty);
    await t.tap(find.byKey(_button));
    await settle(t, 6);
    expect(answer, [true]);
  });
}
