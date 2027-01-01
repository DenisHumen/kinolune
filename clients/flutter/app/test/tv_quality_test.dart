// SPDX-License-Identifier: MPL-2.0
//
// DSN-062 (docs/design/tv-mode.md 4.1): a computer too slow for the glass of
// the TV mode gets the materials of a weak TV box, with the next change of the
// page, and it is remembered for that screen.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/tv_mode/tv_quality.dart';
import 'package:pa_design/pa_design.dart' show PaPerformanceProfile;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const quick = Duration(milliseconds: 6), late_ = Duration(milliseconds: 20);

  late MemoryPreferences prefs;
  late TvQuality quality;
  late Duration now;
  setUp(() {
    prefs = MemoryPreferences();
    quality = TvQuality(prefs)..start(3840, 2160);
    now = Duration.zero;
  });
  tearDown(() => quality.dispose());

  /// A minute of [frames] frames, every [every]th of them late.
  void minute({int frames = 1200, int every = 0}) {
    final step = TvFrameMinutes.minute ~/ frames;
    for (var i = 0; i < frames; i++) {
      now += step;
      quality.timed(every > 0 && i % every == 0 ? late_ : quick, now);
    }
  }

  test('two slow minutes in a row, and only with the next page', () async {
    minute(every: 10);
    minute(every: 10);
    minute();
    expect(quality.quiet, isFalse, reason: 'not before the eyes');
    quality.pageChanged();
    expect(quality.quiet, isTrue);
    expect(quality.of(PaPerformanceProfile.full), PaPerformanceProfile.reduced);

    // Remembered for this screen, not for another one.
    final next = TvQuality(prefs)..start(3840, 2160);
    addTearDown(next.dispose);
    await next.load();
    expect(next.quiet, isTrue);
    next.start(1920, 1080);
    expect(next.quiet, isFalse);

    // The person chose anew.
    await quality.forget();
    expect(quality.quiet, isFalse);
    expect(await prefs.read(Preferences.tvQuietScreens), isNull);
  });

  test('one slow minute, a few late frames and a still screen are nothing', () {
    minute(every: 10);
    minute();
    minute(every: 10);
    minute();
    quality.pageChanged();
    expect(quality.quiet, isFalse, reason: 'not in a row');

    for (var i = 0; i < 4; i++) {
      minute(every: 30);
    }
    quality.pageChanged();
    expect(quality.quiet, isFalse, reason: '97 % are in time');

    for (var i = 0; i < 4; i++) {
      minute(frames: 100, every: 2);
    }
    quality.pageChanged();
    expect(quality.quiet, isFalse, reason: 'too few to say');
  });

  test('the frames of a film are not counted', () {
    quality.busy = () => true;
    for (var i = 0; i < 4; i++) {
      minute(every: 2);
    }
    quality.pageChanged();
    expect(quality.quiet, isFalse);
  });
}
