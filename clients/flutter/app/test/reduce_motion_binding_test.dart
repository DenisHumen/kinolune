// SPDX-License-Identifier: MPL-2.0
//
// BUG-134: Flutter's own animations ask the binding about Reduce Motion, not
// MediaQuery. The mixin of the app's binding runs here on the test binding.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/twitch/chat/sent_bubble.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/reduce_motion.dart';
import 'package:material_ui/material_ui.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding
    with ReduceMotionBinding {}

void main() {
  _Binding();

  test('an existing binding is kept', () {
    expect(KinoluneBinding.ensureInitialized(), isA<_Binding>());
  });

  for (final (name, features, short) in [
    (
      'iOS Reduce Motion',
      const FakeAccessibilityFeatures(reduceMotion: true),
      true,
    ),
    (
      'Android Remove animations',
      const FakeAccessibilityFeatures(disableAnimations: true),
      true,
    ),
    ('neither', const FakeAccessibilityFeatures(), false),
  ]) {
    testWidgets('a stock animation follows the system: $name', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue = features;
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      AnimationController make(AnimationBehavior b) {
        final c = AnimationController(
          vsync: t,
          duration: const Duration(seconds: 1),
          animationBehavior: b,
        );
        return c..forward();
      }

      final motion = make(AnimationBehavior.normal);
      final timer = make(AnimationBehavior.preserve);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(motion.isCompleted, short);
      expect(timer.isCompleted, isFalse);
      // Before the binding looks for running tickers.
      motion.dispose();
      timer.dispose();
    });
  }

  testWidgets('a sent chat message stays readable with Reduce Motion', (
    t,
  ) async {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    var done = false;
    await t.pumpWidget(
      MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: Scaffold(
          body: SentBubble(
            data: SentBubbleData(kind: SentBubbleKind.sent),
            reduceMotion: true,
            onDone: () => done = true,
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(done, isFalse);
    await t.pump(const Duration(seconds: 1));
    expect(done, isTrue);
  });
}
