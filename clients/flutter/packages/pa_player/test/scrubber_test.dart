// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';

/// BUG-442: the pill of the player bar stands on the end of what was played,
/// and a screen reader can move it.
void main() {
  const knob = ValueKey('scrubber-knob');
  const total = Duration(minutes: 100);

  Future<List<Duration>> pump(WidgetTester t, Duration at) async {
    final sought = <Duration>[];
    await t.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 400,
            child: Material(
              child: Scrubber(
                inline: true,
                position: at,
                duration: total,
                onSeek: sought.add,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return sought;
  }

  /// The line itself: the box the knob's stack lays out in.
  Rect line(WidgetTester t) => t.getRect(
    find.ancestor(of: find.byKey(knob), matching: find.byType(Stack)).first,
  );

  testWidgets('the pill is centred on the end of the played part', (t) async {
    for (final minutes in [10, 25, 50, 75, 90]) {
      await pump(t, Duration(minutes: minutes));
      final bar = line(t);
      expect(
        t.getCenter(find.byKey(knob)).dx,
        moreOrLessEquals(bar.left + bar.width * minutes / 100, epsilon: .01),
        reason: '$minutes min',
      );
    }
  });

  testWidgets('at both ends the drawn pill stays on the line', (t) async {
    const half = 34 * .56 / 2;
    await pump(t, Duration.zero);
    expect(
      t.getCenter(find.byKey(knob)).dx,
      moreOrLessEquals(line(t).left + half, epsilon: .01),
    );
    await pump(t, total);
    expect(
      t.getCenter(find.byKey(knob)).dx,
      moreOrLessEquals(line(t).right - half, epsilon: .01),
    );
  });

  testWidgets('a screen reader moves the position', (t) async {
    final handle = t.ensureSemantics();
    final sought = await pump(t, const Duration(seconds: 5));
    final node = t.getSemantics(find.byType(Scrubber));
    expect(
      node,
      matchesSemantics(
        label: 'Position',
        value: '0:05 / 1:40:00',
        increasedValue: '0:15',
        decreasedValue: '0:00',
        isSlider: true,
        isFocusable: true,
        hasFocusAction: true,
        hasIncreaseAction: true,
        hasDecreaseAction: true,
      ),
    );
    final owner = t.binding.pipelineOwner.semanticsOwner!;
    owner.performAction(node.id, SemanticsAction.increase);
    owner.performAction(node.id, SemanticsAction.decrease);
    expect(sought, [const Duration(seconds: 15), Duration.zero]);
    handle.dispose();
  });

  test('the speed is written as the language writes numbers', () {
    final en = PaPlayerStrings.forLocale(const Locale('en'));
    final uk = PaPlayerStrings.forLocale(const Locale('uk'));
    expect(en.times(1.25), '1.25×');
    expect(uk.times(1.25), '1,25×');
    expect(uk.times(2), '2×');
  });
}
