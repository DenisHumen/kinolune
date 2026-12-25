// SPDX-License-Identifier: MPL-2.0
//
// UI-080: the fold the iOS runner reports becomes a display feature.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/device_fold.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaFold;

const _window = Size(669, 951);
const _payload = [20.0, 455.0, 649.0, 495.0, 669.0, 951.0];

void main() {
  test('reads the strip and its window, and nothing else', () {
    final strip = DeviceFold.parse(_payload)!;
    expect(strip.bounds, const Rect.fromLTRB(20, 455, 649, 495));
    expect(strip.window, _window);
    for (final bad in [
      null,
      'fold',
      const <Object?>[1, 2, 3, 4],
      const <Object?>[1, 2, 3, 4, 5, 'six'],
    ]) {
      expect(DeviceFold.parse(bad), isNull, reason: '$bad');
    }
  });

  test('the strip crosses the window; one of another size is left out', () {
    final strip = DeviceFold.parse(_payload);
    const data = MediaQueryData(size: _window);
    final f = DeviceFold.media(data, strip).displayFeatures.single;
    expect(f.bounds, const Rect.fromLTRB(0, 455, 669, 495));
    expect(DeviceFold.media(data, null), same(data));
    const closed = MediaQueryData(size: Size(466, 678));
    expect(DeviceFold.media(closed, strip).displayFeatures, isEmpty);
  });

  testWidgets('follows the device while the app runs', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = _window;
    addTearDown(t.view.reset);
    const channel = MethodChannel('test/fold');
    Object? now = _payload;
    final messenger = t.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'get');
        return now;
      });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    PaFold? seen;
    await t.pumpWidget(
      FoldMedia(
        source: DeviceFold(channel: channel, supported: true),
        child: Builder(
          builder: (context) {
            seen = PaFold.of(context);
            return const SizedBox.expand();
          },
        ),
      ),
    );
    await t.pump();
    expect(seen?.horizontal, isTrue);

    // Opened flat.
    now = null;
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('changed')),
      (_) {},
    );
    await t.pump();
    expect(seen, isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a platform without a fold is not asked', (t) async {
    const channel = MethodChannel('test/fold-off');
    var asked = false;
    final messenger = t.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (_) async => asked = true);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await DeviceFold(channel: channel, supported: false).start();
    expect(asked, isFalse);
  });
}
