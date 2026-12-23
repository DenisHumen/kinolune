// SPDX-License-Identifier: MPL-2.0
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player_apple/pa_player_apple.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('PaPlayerApple', () {
    test(
      'open sends the OpenRequest with Now Playing fields and returns the final state',
      () async {
        MethodCall? sent;
        messenger.setMockMethodCallHandler(PaPlayerApple.channel, (call) async {
          sent = call;
          return jsonEncode({'position_ms': 4200, 'completed': false});
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(PaPlayerApple.channel, null),
        );

        final state = await PaPlayerApple.open(
          const [
            PlayerItem(
              'file:///m/a.mkv',
              title: 'A',
              subtitle: 'Show · S1E1',
              artworkPath: '/tmp/a.jpg',
            ),
            PlayerItem('file:///m/b.mkv'),
          ],
          index: 1,
          startPositionMs: 1500,
          play: false,
        );

        expect(sent!.method, 'open');
        final args = (sent!.arguments as Map).cast<String, Object?>();
        expect(args['native_osd'], false);
        expect(args['osd_entrypoint'], 'osdMain');
        expect(jsonDecode(args['request']! as String), {
          'items': [
            {
              'uri': 'file:///m/a.mkv',
              'title': 'A',
              'subtitle': 'Show · S1E1',
              'artwork': '/tmp/a.jpg',
            },
            {'uri': 'file:///m/b.mkv'},
          ],
          'index': 1,
          'start_position_ms': 1500,
          'play': false,
        });
        expect(state, {'position_ms': 4200, 'completed': false});
      },
    );

    test('our own engine is asked for in the request', () async {
      Object? request;
      messenger.setMockMethodCallHandler(PaPlayerApple.channel, (call) async {
        request = jsonDecode((call.arguments as Map)['request'] as String);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PaPlayerApple.channel, null),
      );

      await PaPlayerApple.open(const [
        PlayerItem(
          '/m/a.mkv',
          facts: {
            'container': 'matroska,webm',
            'hdr': ['hdr10'],
          },
        ),
      ], ownEngine: true);
      expect((request! as Map)['own_engine'], true);
      expect(((request! as Map)['items'] as List).single, {
        'uri': '/m/a.mkv',
        'facts': {
          'container': 'matroska,webm',
          'hdr': ['hdr10'],
        },
      });
    });

    test('rejects an empty playlist', () {
      expect(() => PaPlayerApple.open(const []), throwsArgumentError);
    });

    test('prewarm and PiP support go to the plugin channel', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(PaPlayerApple.channel, (call) async {
        calls.add(call);
        return call.method == 'isPictureInPictureSupported' ? true : null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PaPlayerApple.channel, null),
      );

      await PaPlayerApple.prewarmOsd(osdEntrypoint: 'myOsd');
      expect(await PaPlayerApple.isPictureInPictureSupported(), isTrue);
      expect(calls.map((c) => '${c.method}:${c.arguments}'), [
        'prewarmOsd:{osd_entrypoint: myOsd}',
        'isPictureInPictureSupported:null',
      ]);
    });
  });

  group('PlayerOsdBridge', () {
    const commands = MethodChannel('test/osd');
    const events = EventChannel('test/events');

    Future<void> fromNative(String method, [Object? arguments]) =>
        messenger.handlePlatformMessage(
          commands.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );

    test(
      'commands map to the contract, PiP and AirPlay; errors keep their kind',
      () async {
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(commands, (call) async {
          calls.add(call);
          if (call.method == 'jump') {
            throw PlatformException(code: 'invalid_argument');
          }
          if (call.method == 'stats') {
            return jsonEncode({'video_codec': 'hevc', 'dropped_frames': 0});
          }
          return null;
        });
        messenger.setMockStreamHandler(
          events,
          MockStreamHandler.inline(onListen: (_, _) {}),
        );
        addTearDown(() => messenger.setMockMethodCallHandler(commands, null));

        final osd = PlayerOsdBridge(commands: commands, events: events);
        await osd.seek(7000);
        await osd.setRepeat('all');
        await osd.setAudioTrack('2');
        await osd.setSubtitleTrack(null);
        await osd.addExternalSubtitle('file:///s.srt', title: 'RU');
        expect((await osd.stats())['video_codec'], 'hevc');
        await osd.startPictureInPicture();
        await osd.stopPictureInPicture();
        await osd.showRoutePicker();
        await osd.close();
        await expectLater(
          osd.jump(5),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'invalid_argument',
            ),
          ),
        );
        expect(calls.map((c) => '${c.method}:${c.arguments}'), [
          'seek:7000',
          'setRepeat:all',
          'setAudioTrack:2',
          'setSubtitleTrack:null',
          'addExternalSubtitle:{uri: file:///s.srt, title: RU}',
          'stats:null',
          'startPictureInPicture:null',
          'stopPictureInPicture:null',
          'showRoutePicker:null',
          'close:null',
          'jump:5',
        ]);
        await osd.dispose();
      },
    );

    test(
      'events update the state in order, starting with the snapshot',
      () async {
        late MockStreamHandlerEventSink sink;
        messenger.setMockStreamHandler(
          events,
          MockStreamHandler.inline(onListen: (_, s) => sink = s),
        );
        final osd = PlayerOsdBridge(commands: commands, events: events);
        final types = <String>[];
        osd.updates.listen((u) => types.add(u.type));
        await pumpEventQueue();

        sink.success(
          jsonEncode({
            'event': {'event': 'snapshot'},
            'state': {'loaded': false},
          }),
        );
        sink.success(
          jsonEncode({
            'event': {'event': 'loading', 'index': 0},
            'state': {'loaded': false, 'playlist_index': 0},
          }),
        );
        sink.success(
          jsonEncode({
            'event': {
              'event': 'position',
              'position_ms': 1200,
              'buffered_ms': 5000,
            },
            'state': {'loaded': true, 'position_ms': 1200},
          }),
        );
        await pumpEventQueue();

        expect(types, ['snapshot', 'loading', 'position']);
        expect(osd.state.value['position_ms'], 1200);
        await osd.dispose();
      },
    );

    test(
      'native notifications: attached resubscribes, PiP and route update the notifiers',
      () async {
        var listens = 0;
        messenger.setMockStreamHandler(
          events,
          MockStreamHandler.inline(onListen: (_, _) => listens++),
        );
        final osd = PlayerOsdBridge(commands: commands, events: events);
        await pumpEventQueue();
        expect(listens, 1);

        await fromNative('attached');
        await pumpEventQueue();
        expect(listens, 2);

        await fromNative('pictureInPicturePossible', true);
        await fromNative('pictureInPicture', true);
        await fromNative('route', {
          'name': 'Living Room',
          'airplay': true,
          'external': true,
        });
        expect(osd.pictureInPictureSupported.value, isTrue);
        expect(osd.pictureInPictureActive.value, isTrue);
        expect(osd.route.value!.name, 'Living Room');
        expect(osd.route.value!.airPlay, isTrue);

        await fromNative('pictureInPicture', false);
        expect(osd.pictureInPictureActive.value, isFalse);
        await osd.dispose();
      },
    );
  });
}
