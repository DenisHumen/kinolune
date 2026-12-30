// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/system/hdr_window.dart';
import 'package:pa_player/testing.dart';

/// A fake player that can also draw into a window.
class _Engine extends FakePlayerEngine implements NativeVideoEngine {
  @override
  final ValueNotifier<VideoWindowUse> windowUse = ValueNotifier(
    VideoWindowUse.none,
  );
  final log = <String>[];
  bool works = true;
  NativeVideoTarget? target;

  @override
  Future<bool> showInWindow(NativeVideoTarget target) async {
    log.add('window ${target.handle}');
    if (works) this.target = target;
    return works;
  }

  @override
  Future<void> showInTexture() async {
    log.add('texture');
    target = null;
  }
}

void main() {
  const channel = MethodChannel(HdrWindow.channelName);
  late List<String> calls;
  late bool monitorHdr;

  setUp(() {
    calls = [];
    monitorHdr = true;
  });

  void answer(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      return switch (call.method) {
        'hdr' => monitorHdr,
        'open' => 42,
        _ => null,
      };
    });
  }

  Future<void> changed(WidgetTester tester) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('changed')),
      (_) {},
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  testWidgets('an HDR film goes to the window while the monitor shows HDR', (
    tester,
  ) async {
    answer(tester);
    final hdr = HdrWindow(enabled: true);
    final engine = _Engine();
    hdr.wrap(({bool video = true}) => engine)();

    // An SDR film: the monitor is not even asked.
    await changed(tester);
    expect(calls, isEmpty);

    engine.windowUse.value = VideoWindowUse.hdr;
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(calls, ['hdr', 'open']);
    expect(engine.log, ['window 42']);

    // Nothing changed for the film: it stays where it is.
    await changed(tester);
    expect(engine.log, ['window 42']);

    // "Use HDR" off, or the window no longer in full screen.
    calls.clear();
    monitorHdr = false;
    await changed(tester);
    expect(calls, ['hdr', 'close']);
    expect(engine.log, ['window 42', 'texture']);

    await hdr.dispose();
    engine.windowUse.value = VideoWindowUse.none;
    engine.windowUse.value = VideoWindowUse.hdr;
    await changed(tester);
    expect(calls, ['hdr', 'close'], reason: 'a closed player asks nothing');
  });

  testWidgets('Dolby Vision profile 5 has the window on any monitor', (
    tester,
  ) async {
    expect(VideoWindowUse.of('pq', '5'), VideoWindowUse.always);
    expect(VideoWindowUse.of('pq', '8'), VideoWindowUse.hdr);
    expect(VideoWindowUse.of('hlg', ''), VideoWindowUse.hdr);
    expect(VideoWindowUse.of('bt.1886', ''), VideoWindowUse.none);

    answer(tester);
    monitorHdr = false;
    final hdr = HdrWindow(enabled: true);
    final engine = _Engine();
    hdr.wrap(({bool video = true}) => engine)();
    engine.windowUse.value = VideoWindowUse.always;
    // At once: until then the colours are wrong.
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
    expect(calls, ['open']);
    expect(engine.log, ['window 42']);
    await hdr.dispose();
  });

  testWidgets('the player on top has the window', (tester) async {
    answer(tester);
    final below = HdrWindow(enabled: true);
    final first = _Engine();
    below.wrap(({bool video = true}) => first)();
    first.windowUse.value = VideoWindowUse.hdr;
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(first.log, ['window 42']);

    // A second film over the first one: the window is empty before it goes on.
    final above = HdrWindow(enabled: true);
    final second = _Engine();
    above.wrap(({bool video = true}) => second)();
    second.windowUse.value = VideoWindowUse.hdr;
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await changed(tester);
    expect(first.log, ['window 42', 'texture']);
    expect(second.log, ['window 42']);
    expect(calls.where((c) => c == 'open' || c == 'close'), [
      'open',
      'close',
      'open',
    ]);

    // Closed: the first one goes back.
    await above.dispose();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(first.log, ['window 42', 'texture', 'window 42']);
    await below.dispose();
  });

  testWidgets('an engine that cannot leaves no window behind', (tester) async {
    answer(tester);
    final hdr = HdrWindow(enabled: true);
    final engine = _Engine()..works = false;
    hdr.wrap(({bool video = true}) => engine)();
    engine.windowUse.value = VideoWindowUse.hdr;
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(calls, ['hdr', 'open', 'close']);
    await hdr.dispose();
  });

  test('a window that does not open is no error of the film', () {
    const summary =
        'Error opening/initializing the selected video_out (--vo) device.';
    final trial = WindowTrial();
    bool covers(String prefix, String text) =>
        trial.covers(prefix: prefix, text: text);
    expect(covers('cplayer', summary), isFalse);

    trial.begin();
    expect(covers('vo/gpu-next', 'Failed initializing vulkan device'), isTrue);
    expect(covers('vo/gpu-next/libplacebo', 'Found no suitable'), isTrue);
    expect(covers('ffmpeg/demuxer', 'Invalid data'), isFalse);
    expect(covers('cplayer', summary), isTrue);
    expect(covers('cplayer', summary), isFalse, reason: 'the texture failed');

    trial
      ..begin()
      ..succeeded();
    expect(covers('vo/gpu-next', 'Device lost'), isFalse);
    expect(covers('cplayer', summary), isFalse);
  });

  testWidgets('the window gets the place of the picture in pixels', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.5;
    tester.view.physicalSize = const Size(1500, 900);
    addTearDown(tester.view.reset);
    final places = <Rect>[];
    Widget page(double scale) => Center(
      child: Transform.scale(
        scale: scale,
        child: SizedBox(
          width: 400,
          height: 200,
          child: VideoHole(onPlaced: places.add),
        ),
      ),
    );
    await tester.pumpWidget(MaterialApp(home: page(1)));
    expect(places, [const Rect.fromLTWH(450, 300, 600, 300)]);
    await tester.pumpWidget(MaterialApp(home: page(2)));
    expect(places.last, const Rect.fromLTWH(150, 150, 1200, 600));
  });
}
