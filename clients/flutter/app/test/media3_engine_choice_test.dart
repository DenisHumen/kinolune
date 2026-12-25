// SPDX-License-Identifier: MPL-2.0
//
// PLAY-AND-007: with «Плеер: Media3 (бета)» the core's Auto decides before
// Media3 starts — AVI (MPEG-4 ASP), WMV and the like go to the libmpv
// fallback (the standard player); what Media3 takes, or a file of unknown
// type, stays on Media3.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart' show AppleEngine;
import 'package:kinolune/screens/playback_media3.dart';

import 'support/test_app.dart';

const _avi = TechInfo(
  container: 'avi',
  videoCodec: 'mpeg4',
  audioFormats: ['mp3'],
);

LibraryItem _item(String path) =>
    LibraryItem(id: 'm1', kind: ItemKind.movie, title: 'Film', filePath: path);

void main() {
  final library = FakeLibrary.demo(scanStepDelay: Duration.zero);

  group('engineFacts', () {
    test('the probe names and the file name go to the core', () {
      const tech = TechInfo(
        container: 'matroska,webm',
        videoCodec: 'hevc',
        hdr: [HdrFormat.dolbyVision, HdrFormat.hdr10],
        audioFormats: ['truehd', 'atmos'],
      );
      expect(engineFacts('/media/Dune.mkv', tech), {
        'file_name': '/media/Dune.mkv',
        'container': 'matroska,webm',
        'video_codec': 'hevc',
        'hdr': ['dolby_vision', 'hdr10'],
        'audio_formats': ['truehd', 'atmos'],
      });
    });

    test('without a probe only the name, of the proxy URL too', () {
      expect(engineFacts('http://127.0.0.1:41234/t/src/Old%20Clip.wmv', null), {
        'file_name': '/t/src/Old%20Clip.wmv',
      });
    });
  });

  test('a disc opens in the standard player, a UHD one in Media3', () {
    DiscPlayback disc({bool uhd = false}) => DiscPlayback(
      bluRay: true,
      main: DiscTitle(
        id: '00001',
        durationMs: 5400000,
        angles: const [
          ['/m/Heat.iso/BDMV/STREAM/00001.m2ts'],
        ],
        uhd: uhd,
      ),
    );
    expect(media3PlaysDisc(null), isTrue);
    expect(media3PlaysDisc(disc()), isFalse);
    expect(media3PlaysDisc(disc(uhd: true)), isTrue);
  });

  group('appleEngineFacts', () {
    const channel = MethodChannel(AppleEngine.channelName);
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

    test('only with the Apple engine on; of its own file only', () async {
      final item = _item('/media/film.mkv');
      final s = await demoServices(
        library: FakeLibrary.items(
          [item],
          details: const {
            'm1': ItemDetails(tech: TechInfo(videoCodec: 'hevc', bitDepth: 10)),
          },
        ),
      );
      expect(await appleEngineFacts(s, item, item.playbackUri), isEmpty);

      messenger.setMockMethodCallHandler(channel, (call) async => true);
      await AppleEngine.probe(supported: true);
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        await AppleEngine.probe(supported: true);
      });
      s.appleEngine.value = true;
      expect(
        await appleEngineFacts(s, item, item.playbackUri),
        allOf(
          containsPair('video_codec', 'hevc'),
          containsPair('bit_depth', 10),
          isNot(contains('video_profile')),
        ),
      );
      expect(await appleEngineFacts(s, item, '/media/other.mkv'), {
        'file_name': '/media/other.mkv',
      });
    });
  });

  group('media3Chosen', () {
    test('libmpv from Auto: the standard player plays it', () async {
      Map<String, Object?>? asked;
      final media3 = await media3Chosen(
        library,
        _item('/media/Old.avi'),
        '/media/Old.avi',
        details: () async => _avi,
        choose: (facts) async {
          asked = facts;
          return 'mpv';
        },
      );
      expect(media3, isFalse);
      expect(asked!['container'], 'avi');
      expect(asked!['video_codec'], 'mpeg4');
    });

    test('Media3 from Auto, or no decision: Media3 plays it', () async {
      for (final answer in ['media3', null]) {
        expect(
          await media3Chosen(
            library,
            _item('/media/Dune.mkv'),
            '/media/Dune.mkv',
            details: () async => null,
            choose: (_) async => answer,
          ),
          isTrue,
          reason: '$answer',
        );
      }
    });

    test('a server stream is judged by its URL, not the file', () async {
      var detailsRead = false;
      Map<String, Object?>? asked;
      await media3Chosen(
        library,
        _item('/media/Old.avi'),
        'https://jf.example/videos/1/master.m3u8',
        details: () async {
          detailsRead = true;
          return _avi;
        },
        choose: (facts) async {
          asked = facts;
          return 'media3';
        },
      );
      expect(detailsRead, isFalse);
      expect(asked, {'file_name': '/videos/1/master.m3u8'});
    });

    test('failures keep Media3, which falls back on its own', () async {
      expect(
        await media3Chosen(
          library,
          _item('/media/a.wmv'),
          '/media/a.wmv',
          details: () async => throw StateError('db closed'),
          choose: (_) async => throw PlatformException(code: 'choose_failed'),
        ),
        isTrue,
      );
      expect(
        await media3Chosen(
          library,
          _item('/media/a.wmv'),
          '/media/a.wmv',
          details: () async => null,
          choose: (_) async => throw MissingPluginException(),
        ),
        isTrue,
      );
    });
  });
}
