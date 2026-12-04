// SPDX-License-Identifier: MPL-2.0
//
// BUG-065: clips in the native player (full builds) and the clear message
// when the web view cannot decode H.264 (WebKitGTK without GStreamer
// codecs, Twitch's «Error #4000»). Made-up clips, URLs and qualities; no
// network.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/twitch/channel/clip_native_player.dart';
import 'package:kinolune/screens/twitch/channel/clip_player.dart';
import 'package:kinolune/screens/twitch/twitch_embed_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/twitch_clip_native.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_native.dart';
import 'package:kinolune/twitch/webkit_codecs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _desktop = Size(1280, 800);
const _cdn = 'https://production.assets.clips.twitchcdn.net/made-up';

Finder _key(String k) => find.byKey(ValueKey(k));

const _clip = TwitchClip(
  slug: 'MadeUpClipSlug-abc_123',
  title: 'A made-up clip',
  viewCount: 1234,
  duration: Duration(seconds: 28),
  creatorName: 'someone',
);

List<TwitchClipFile> _files() => const [
  TwitchClipFile(quality: '360', url: '$_cdn/360.mp4', frameRate: 30),
  TwitchClipFile(quality: '1080', url: '$_cdn/1080.mp4', frameRate: 60),
  TwitchClipFile(quality: '720', url: '$_cdn/720.mp4', frameRate: 60),
  TwitchClipFile(quality: '480', url: '', frameRate: 30),
];

class _ClipSession implements TwitchClipSession {
  _ClipSession(this.upstream, this.url);

  final String upstream;
  bool closed = false;

  @override
  final String url;

  @override
  void close() => closed = true;
}

class _ClipSource implements TwitchClipSource {
  Object? error;
  final opened = <_ClipSession>[];
  final resolved = <String>[];

  @override
  Future<TwitchNativeStream> resolveClip(String slug) async {
    resolved.add(slug);
    final e = error;
    if (e != null) throw e;
    return twitchClipStream(_files());
  }

  @override
  TwitchClipSession openClip(String url) {
    final s = _ClipSession(
      url,
      'http://127.0.0.1:9/token/clip.mp4?n=${opened.length}',
    );
    opened.add(s);
    return s;
  }
}

/// The clip page's web view: records pages and the page's message hook.
class _Surfaces {
  final pages = <String>[];
  final posts = <void Function(String)>[];
  var disposed = 0;

  TwitchEmbedSurface call({
    required String html,
    required Uri baseUrl,
    required void Function(String message) onMessage,
    required void Function(Uri url) onExternalLink,
    void Function(bool fullscreen)? onFullscreen,
    VoidCallback? onBack,
  }) {
    pages.add(html);
    posts.add(onMessage);
    return _Surface(this);
  }
}

class _Surface implements TwitchEmbedSurface {
  _Surface(this.owner);

  final _Surfaces owner;

  @override
  Widget build(BuildContext context) =>
      const SizedBox.expand(key: ValueKey('fake-clip-webview'));

  @override
  Future<void> runJavaScript(String script) async {}

  @override
  void dispose() => owner.disposed++;
}

Future<void> _pumpScreen(WidgetTester t, Widget screen) async {
  setSurface(t, _desktop);
  final services = await twitchServices();
  await t.pumpWidget(testApp(services, section: Section.twitch));
  await settle(t);
  final context = t.element(find.byType(Scaffold).first);
  // ignore: unawaited_futures
  Navigator.of(
    context,
    rootNavigator: true,
  ).push(MaterialPageRoute<void>(builder: (_) => screen));
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() {
    debugTwitchClipSurface = null;
    debugWebKitH264Available = null;
  });

  group('clip qualities', () {
    test('labels: height, frame rate above 30, the best is the source', () {
      final stream = twitchClipStream(_files());
      expect(stream.qualities.map((q) => q.label), [
        '1080p60',
        '720p60',
        '360p',
      ]);
      expect(stream.qualities.first.isSource, isTrue);
      expect(stream.qualities.skip(1).any((q) => q.isSource), isFalse);
      expect(stream.qualities.first.url, '$_cdn/1080.mp4');
      expect(stream.audioOnly, isNull);
    });

    test('the remembered quality picks the file', () {
      final stream = twitchClipStream(_files());
      String? pick(String? pref) => pickClipQuality(stream, pref)?.url;
      expect(pick(null), '$_cdn/1080.mp4');
      expect(pick('source'), '$_cdn/1080.mp4');
      expect(pick('720'), '$_cdn/720.mp4');
      expect(pick('480'), '$_cdn/360.mp4');
      expect(pick('160'), '$_cdn/360.mp4');
      // Clips have no audio rendition: the smallest file.
      expect(pick('audio_only'), '$_cdn/360.mp4');
      expect(pickClipQuality(twitchClipStream(const []), null), isNull);
    });

    test('a quality without a number keeps Twitch\'s label', () {
      final q = twitchClipQuality(quality: 'hd', url: 'u');
      expect(q.label, 'hd');
      expect(q.height, 0);
      expect(twitchClipQuality(quality: '1080p', url: 'u').height, 1080);
    });
  });

  group('codecs', () {
    test('an H.264 decoder plugin is recognised by file name', () {
      expect(
        gstreamerHasH264(['libgstcoreelements.so', 'libgstlibav.so']),
        isTrue,
      );
      expect(gstreamerHasH264(['libgstopenh264.so']), isTrue);
      expect(gstreamerHasH264(['libgstnvcodec.so']), isTrue);
      // plugins-base/good only: what a fresh Ubuntu has.
      expect(
        gstreamerHasH264([
          'libgstcoreelements.so',
          'libgstplayback.so',
          'libgstisomp4.so',
          'libgstvideo4linux2.so',
        ]),
        isFalse,
      );
    });

    test('plugin directories: environment first, then the system ones', () {
      final dirs = gstreamerPluginDirs({
        'GST_PLUGIN_PATH': '/opt/a:/opt/b',
        'GST_PLUGIN_SYSTEM_PATH_1_0': '/sys/c',
      });
      expect(dirs.take(3), ['/opt/a', '/opt/b', '/sys/c']);
      expect(dirs, contains('/usr/lib/x86_64-linux-gnu/gstreamer-1.0'));
      expect(dirs, contains('/usr/lib64/gstreamer-1.0'));
    });

    test('the install command follows /etc/os-release', () {
      expect(
        gstreamerInstallCommand('NAME="Ubuntu"\nID=ubuntu\nID_LIKE=debian\n'),
        'sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-bad',
      );
      expect(
        gstreamerInstallCommand('ID=linuxmint\nID_LIKE="ubuntu debian"\n'),
        startsWith('sudo apt install'),
      );
      expect(
        gstreamerInstallCommand('ID=fedora\n'),
        'sudo dnf install gstreamer1-plugin-libav gstreamer1-plugin-openh264',
      );
      expect(
        gstreamerInstallCommand(
          'ID="opensuse-tumbleweed"\nID_LIKE="opensuse suse"',
        ),
        startsWith('sudo zypper install'),
      );
      expect(gstreamerInstallCommand('ID=arch\n'), startsWith('sudo pacman'));
      expect(gstreamerInstallCommand('ID=nixos\n'), isNull);
      expect(gstreamerInstallCommand(''), isNull);
    });

    test('the clip page reports its codecs', () {
      expect(clipPageLacksH264('{"event":"codecs","h264":false}'), isTrue);
      expect(clipPageLacksH264('{"event":"codecs","h264":true}'), isFalse);
      expect(clipPageLacksH264('{"event":"ready"}'), isNull);
      expect(clipPageLacksH264('not json'), isNull);
      final html = twitchClipHtml(_clip.slug, parent: 'kino.test');
      expect(html, contains("event: 'codecs'"));
      expect(html, contains('avc1.'));
      expect(html, isNot(contains('gql')));
    });
  });

  group('codec message', () {
    testWidgets('known before: no web view, the command and Twitch', (t) async {
      final surfaces = _Surfaces();
      await _pumpScreen(
        t,
        TwitchClipScreen(
          clip: _clip,
          surface: surfaces.call,
          codecsMissing: true,
          installCommand:
              'sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-bad',
        ),
      );
      final l = t.element(find.byType(Scaffold).last).l10n;
      expect(surfaces.pages, isEmpty);
      expect(_key('twitch-clip-codec-missing'), findsOneWidget);
      expect(find.text(l.twitchClipCodecTitle), findsOneWidget);
      expect(find.text(l.twitchClipCodecBody), findsOneWidget);
      expect(
        find.text(
          'sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-bad',
        ),
        findsOneWidget,
      );
      expect(_key('twitch-clip-loading'), findsNothing);

      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await t.tap(_key('twitch-clip-codec-copy'));
      await settle(t, 4);
      expect(copied, startsWith('sudo apt install gstreamer1.0-libav'));
      expect(find.text(l.statusCopied), findsOneWidget);

      await t.tap(_key('twitch-clip-codec-open'));
      await settle(t, 4);
      expect(_key('twitch-open-dialog'), findsOneWidget);
      expect(find.text(_clip.url), findsOneWidget);
      await capture(t, 'bug065-desktop-clip-codec-missing');
    });

    testWidgets('unknown distribution: the general hint', (t) async {
      await _pumpScreen(
        t,
        TwitchClipScreen(
          clip: _clip,
          surface: _Surfaces().call,
          codecsMissing: true,
          installCommand: null,
        ),
      );
      final l = t.element(find.byType(Scaffold).last).l10n;
      // Off Linux (the test host may be any) there is no command either.
      if (systemGstreamerInstallCommand() == null) {
        expect(find.text(l.twitchClipCodecBodyNoCommand), findsOneWidget);
        expect(_key('twitch-clip-codec-copy'), findsNothing);
      }
      expect(_key('twitch-clip-codec-open'), findsOneWidget);
    });

    testWidgets('the page says no H.264: the embed gives way', (t) async {
      final surfaces = _Surfaces();
      await _pumpScreen(
        t,
        TwitchClipScreen(
          clip: _clip,
          surface: surfaces.call,
          installCommand: 'sudo dnf install gstreamer1-plugin-libav',
        ),
      );
      expect(_key('fake-clip-webview'), findsOneWidget);
      expect(_key('twitch-clip-codec-missing'), findsNothing);
      surfaces.posts.single('{"event":"codecs","h264":true}');
      await settle(t, 2);
      expect(_key('fake-clip-webview'), findsOneWidget);
      surfaces.posts.single('{"event":"codecs","h264":false}');
      await settle(t, 4);
      expect(_key('fake-clip-webview'), findsNothing);
      expect(_key('twitch-clip-codec-missing'), findsOneWidget);
      expect(_key('twitch-clip-loading'), findsNothing);
      expect(surfaces.disposed, 1);
    });
  });

  group('native player', () {
    Future<(AppServices, _ClipSource, List<FakePlayerEngine>)> open(
      WidgetTester t, {
      Object? error,
      String? quality,
      bool embed = false,
    }) async {
      setSurface(t, _desktop);
      final engines = <FakePlayerEngine>[];
      final services = await twitchServices(
        twitchNative: true,
        engineFactory: ({bool video = true}) {
          final e = FakePlayerEngine(
            loadedDuration: const Duration(seconds: 28),
          );
          engines.add(e);
          return e;
        },
      );
      if (quality != null) {
        await services.preferences.write(Preferences.twitchQuality, quality);
      }
      final source = _ClipSource()..error = error;
      services.twitch
        ..clipSource = source
        ..nativePlayer = (_, _) async {};
      if (embed) services.twitch.embedPlayer = (_, _) async {};
      await t.pumpWidget(testApp(services, section: Section.twitch));
      await settle(t);
      final context = t.element(find.byType(Scaffold).first);
      // ignore: unawaited_futures
      playTwitchClip(context, _clip);
      await settle(t, 8);
      return (services, source, engines);
    }

    testWidgets('full build: the clip plays in our player', (t) async {
      final (services, source, engines) = await open(t, quality: '720');
      expect(source.resolved, [_clip.slug]);
      expect(_key('twitch-clip-native-${_clip.slug}'), findsOneWidget);
      expect(find.byType(PlayerScreen), findsOneWidget);
      // The proxy in front of the remembered quality's file.
      expect(source.opened.single.upstream, '$_cdn/720.mp4');
      final state = t.state<TwitchClipNativeScreenState>(
        find.byType(TwitchClipNativeScreen),
      );
      expect(state.playingUrl, source.opened.single.url);
      expect(state.quality?.label, '720p60');
      expect(engines, isNotEmpty);
      expect(engines.last.uris.last, source.opened.single.url);

      // Another quality: a new proxy, the old one closed, remembered.
      await state.setQuality(twitchClipStream(_files()).qualities.first);
      await settle(t, 6);
      expect(source.opened.last.upstream, '$_cdn/1080.mp4');
      expect(source.opened.first.closed, isTrue);
      expect(
        await services.preferences.read(Preferences.twitchQuality),
        'source',
      );
      await capture(t, 'bug065-desktop-clip-native');

      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      expect(source.opened.last.closed, isTrue);
    });

    testWidgets('GQL refuses: the clip embed takes over', (t) async {
      final surfaces = _Surfaces();
      debugTwitchClipSurface = surfaces.call;
      final (_, source, _) = await open(
        t,
        error: const TwitchNativeError('embed', fallsBackToEmbed: true),
        embed: true,
      );
      expect(source.resolved, [_clip.slug]);
      expect(_key('twitch-clip-native-${_clip.slug}'), findsNothing);
      expect(_key('twitch-clip-player-${_clip.slug}'), findsOneWidget);
      expect(surfaces.pages.last, contains('clips.twitch.tv/embed?clip='));
      expect(source.opened, isEmpty);
    });

    testWidgets('a network error: retry and «Открыть на Twitch»', (t) async {
      final (_, source, _) = await open(
        t,
        error: const TwitchNativeError('network'),
      );
      expect(_key('twitch-clip-native-failed'), findsOneWidget);
      expect(_key('twitch-clip-native-open'), findsOneWidget);
      source.error = null;
      await t.tap(_key('twitch-clip-native-retry'));
      await settle(t, 8);
      expect(_key('twitch-clip-native-failed'), findsNothing);
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(source.opened.single.upstream, '$_cdn/1080.mp4');
    });
  });
}
