// SPDX-License-Identifier: MPL-2.0
//
// TWI-044: RollingCount rolls changed digits instead of jumping, keeps its
// width steady, honours Reduce Motion and announces only the final number.

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/widgets/rolling_count.dart';

final _frame = find.byKey(const ValueKey('rolling-count-frame'));

Widget _host(
  int value, {
  bool reduceMotion = false,
  bool compact = false,
  String locale = 'en',
  String Function(int)? format,
}) => MaterialApp(
  locale: Locale(locale),
  supportedLocales: const [Locale('en'), Locale('ru'), Locale('uk')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Scaffold(
      body: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('LIVE', key: ValueKey('left')),
            RollingCount(
              key: const ValueKey('count'),
              value: value,
              compact: compact,
              format: format,
              style: const TextStyle(fontSize: 20),
            ),
            const Text('viewers', key: ValueKey('right')),
          ],
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('1,234 → 1,260 rolls through frames and settles in 1 s', (
    tester,
  ) async {
    await tester.pumpWidget(_host(1234));
    expect(find.text('1,234'), findsOneWidget);
    await tester.pumpWidget(_host(1260));
    await tester.pump(const Duration(milliseconds: 200));
    // Mid-roll: the frame, not the final text; old and new digits both
    // visible, the unchanged "1," in place.
    expect(_frame, findsOneWidget);
    expect(find.text('1,260'), findsNothing);
    expect(
      find.descendant(of: _frame, matching: find.text('3')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _frame, matching: find.text('6')),
      findsOneWidget,
    );
    // The new "6" is still on its way in (below its final place: up).
    final six = tester.getTopLeft(
      find.descendant(of: _frame, matching: find.text('6')),
    );
    final one = tester.getTopLeft(
      find.descendant(of: _frame, matching: find.text('1')),
    );
    expect(six.dy, greaterThan(one.dy));
    await tester.pump(const Duration(milliseconds: 800));
    expect(_frame, findsNothing);
    expect(find.text('1,260'), findsOneWidget);
  });

  testWidgets('a falling number rolls down', (tester) async {
    await tester.pumpWidget(_host(1260));
    await tester.pumpWidget(_host(1234));
    await tester.pump(const Duration(milliseconds: 200));
    final three = tester.getTopLeft(
      find.descendant(of: _frame, matching: find.text('3')),
    );
    final one = tester.getTopLeft(
      find.descendant(of: _frame, matching: find.text('1')),
    );
    // The new digit comes in from above.
    expect(three.dy, lessThan(one.dy));
    await tester.pumpAndSettle();
    expect(find.text('1,234'), findsOneWidget);
  });

  testWidgets('Reduce Motion: the new number at once', (tester) async {
    await tester.pumpWidget(_host(1234, reduceMotion: true));
    await tester.pumpWidget(_host(1260, reduceMotion: true));
    expect(_frame, findsNothing);
    expect(find.text('1,260'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(_frame, findsNothing);
  });

  Future<void> steadyWidth(
    WidgetTester tester,
    int from,
    int to, {
    bool compact = false,
    String locale = 'en',
    String Function(int)? format,
  }) async {
    await tester.pumpWidget(
      _host(from, compact: compact, locale: locale, format: format),
    );
    final left = tester.getSize(find.byKey(const ValueKey('left')));
    final right = tester.getSize(find.byKey(const ValueKey('right')));
    final w0 = tester.getSize(find.byKey(const ValueKey('count'))).width;
    await tester.pumpWidget(
      _host(to, compact: compact, locale: locale, format: format),
    );
    final widths = <double>[w0];
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      widths.add(tester.getSize(find.byKey(const ValueKey('count'))).width);
      // The neighbours never change size.
      expect(tester.getSize(find.byKey(const ValueKey('left'))), left);
      expect(tester.getSize(find.byKey(const ValueKey('right'))), right);
    }
    await tester.pumpAndSettle();
    final w1 = tester.getSize(find.byKey(const ValueKey('count'))).width;
    widths.add(w1);
    // The width moves one way only, from the old string's to the new
    // one's, with no jump at the end.
    final grows = w1 >= w0;
    for (var i = 1; i < widths.length; i++) {
      if (grows) {
        expect(widths[i], greaterThanOrEqualTo(widths[i - 1] - 0.01));
      } else {
        expect(widths[i], lessThanOrEqualTo(widths[i - 1] + 0.01));
      }
    }
    final steps = [
      for (var i = 1; i < widths.length; i++) (widths[i] - widths[i - 1]).abs(),
    ];
    final biggest = steps.reduce((a, b) => a > b ? a : b);
    expect(biggest, lessThan((w1 - w0).abs() * .6 + 0.01));
  }

  testWidgets('9,999 → 10,000 widens smoothly, neighbours stay', (
    tester,
  ) async {
    await steadyWidth(tester, 9999, 10000);
    expect(find.text('10,000'), findsOneWidget);
  });

  testWidgets('«999,9 тыс.» → «1 млн» widens smoothly in Russian', (
    tester,
  ) async {
    String ru(int n) => n < 1000000 ? '999,9 тыс.' : '1 млн';
    await steadyWidth(tester, 999900, 1000000, locale: 'ru', format: ru);
    expect(find.text('1 млн'), findsOneWidget);
  });

  testWidgets('compact formats follow the locale and roll too', (
    tester,
  ) async {
    await tester.pumpWidget(_host(12345, compact: true));
    expect(find.text('12.3K'), findsOneWidget);
    await tester.pumpWidget(_host(12456, compact: true));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_frame, findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('12.5K'), findsOneWidget);
    expect(formatCount('ru', 12345, compact: true), '12,3 тыс.');
    expect(formatCount('uk', 12345), '12 345');
  });

  testWidgets('digits are tabular: a digit change keeps the width', (
    tester,
  ) async {
    await tester.pumpWidget(_host(1111));
    final w0 = tester.getSize(find.byKey(const ValueKey('count'))).width;
    await tester.pumpWidget(_host(8888));
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        tester.getSize(find.byKey(const ValueKey('count'))).width,
        moreOrLessEquals(w0, epsilon: .01),
      );
    }
  });

  testWidgets('screen readers get the final number only', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_host(1234));
    await tester.pumpWidget(_host(1260));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.bySemanticsLabel('1,260'), findsOneWidget);
    expect(find.bySemanticsLabel('1,234'), findsNothing);
    expect(find.bySemanticsLabel('6'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('1,260'), findsOneWidget);
    semantics.dispose();
  });
}
