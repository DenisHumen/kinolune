// SPDX-License-Identifier: MPL-2.0
//
// UI-054: online trailers in the desktop web view (WebView2, WebKitGTK of
// TWI-029) instead of the browser; none without the runtime; WebKitGTK's
// one native view taken in turns by the banner and the full screen.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart' show Trailer, TrailerSource;
import 'package:kinolune/screens/twitch/twitch_embed_desktop.dart'
    show EmbedWaiting, linuxTwitchWebViewChannel;
import 'package:kinolune/screens/twitch/twitch_embed_screen.dart'
    show TwitchEmbedSurface, TwitchEmbedSurfaceFactory;
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:kinolune/twitch/twitch_embed.dart' show TwitchEmbedEngine;
import 'package:kinolune/widgets/popup_route_watch.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerEngine;

const _youtube = Trailer(
  source: TrailerSource.youtube,
  url: 'https://www.youtube.com/watch?v=abcdefghijk',
  videoKey: 'abcdefghijk',
  name: 'Official Trailer',
  language: 'en',
);

class _View implements TwitchEmbedSurface {
  _View(this.html, this.onMessage);
  final String html;
  final void Function(String) onMessage;
  final scripts = <String>[];
  var disposed = false;

  @override
  Widget build(BuildContext context) => const SizedBox();

  @override
  Future<void> runJavaScript(String script) async => scripts.add(script);

  @override
  void dispose() => disposed = true;
}

(TwitchEmbedSurfaceFactory, List<_View>) _factory() {
  final made = <_View>[];
  TwitchEmbedSurface make({
    required String html,
    required Uri baseUrl,
    required void Function(String message) onMessage,
    required void Function(Uri url) onExternalLink,
    void Function(bool fullscreen)? onFullscreen,
    VoidCallback? onBack,
  }) {
    final v = _View(html, onMessage);
    made.add(v);
    return v;
  }

  return (make, made);
}

PlayerEngine _noEngine({bool video = true}) => throw UnimplementedError();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TrailerPlatform.desktopWeb = null;
    TrailerPlatform.desktopWebExclusive = false;
  });

  test(
    'the runtime decides: WebKitGTK found, missing, not a desktop',
    () async {
      await registerDesktopTrailerEmbed(
        engine: TwitchEmbedEngine.webKitGtk,
        available: (_) async => true,
      );
      expect(TrailerPlatform.desktopWeb, isNotNull);
      expect(TrailerPlatform.desktopWebExclusive, isTrue);
      expect(TrailerPlatform().webEmbed, isTrue);

      await registerDesktopTrailerEmbed(
        engine: TwitchEmbedEngine.webView2,
        available: (_) async => false,
      );
      expect(TrailerPlatform.desktopWeb, isNull);

      await registerDesktopTrailerEmbed(
        engine: TwitchEmbedEngine.webView2,
        available: (_) async => throw StateError('no registry'),
      );
      expect(TrailerPlatform.desktopWeb, isNull);

      await registerDesktopTrailerEmbed(
        engine: TwitchEmbedEngine.webviewFlutter,
        available: (_) async => true,
      );
      expect(TrailerPlatform.desktopWeb, isNull);
    },
  );

  test('an online trailer gets the desktop web view with the embed page', () {
    final (factory, made) = _factory();
    TrailerPlatform.desktopWeb = factory;
    final s = TrailerPlatform().surface(
      _youtube,
      muted: true,
      loop: true,
      engines: _noEngine,
    );
    expect(s, isA<DesktopWebTrailerSurface>());
    expect(made.single.html, contains('youtube-nocookie.com'));
    expect(made.single.html, contains('"key":"abcdefghijk"'));
    // The TWI-029 views name their channel KinoluneEmbed.
    expect(made.single.html, contains('KinoluneEmbed.postMessage'));
    s!.dispose();
  });

  test('without a runtime no online trailer is offered', () {
    TrailerPlatform.desktopWeb = null;
    final p = TrailerPlatform();
    // The test host is a desktop without webview_flutter.
    expect(p.webEmbed, isFalse);
    expect(
      p.surface(_youtube, muted: true, loop: true, engines: _noEngine),
      isNull,
    );
  });

  test('page events: playing shows, error fails', () {
    final (factory, made) = _factory();
    final s = DesktopWebTrailerSurface('<p>', factory);
    made.single.onMessage('ready');
    expect(s.showing.value, isFalse);
    made.single.onMessage('playing');
    expect(s.showing.value, isTrue);
    made.single.onMessage('error');
    expect(s.failed.value, isTrue);
    expect(s.refused, isFalse, reason: 'may be the network');
    expect(s.showing.value, isFalse);
    s.dispose();
  });

  // UI-036: only YouTube's «not embeddable» errors bring the next video.
  test('page events: a video that never plays embedded is refused', () {
    final (factory, made) = _factory();
    final s = DesktopWebTrailerSurface('<p>', factory);
    made.single.onMessage('refused');
    expect(s.failed.value, isTrue);
    expect(s.refused, isTrue);
    s.dispose();
  });

  test('WebKitGTK: banner, then full screen, then the banner again', () async {
    final (factory, made) = _factory();
    final banner = DesktopWebTrailerSurface('banner', factory, exclusive: true);
    expect(DesktopWebTrailerSurface.owner, same(banner));
    final full = DesktopWebTrailerSurface('full', factory, exclusive: true);
    expect(DesktopWebTrailerSurface.owner, same(full));
    // The banner let go without closing the view the full screen reuses.
    expect(made[0].disposed, isFalse);
    await full.play();
    expect(made[1].scripts.last, contains('kinolune.play'));

    // Back on the page: the banner takes the view again before the full
    // screen's route is gone; the full screen then closes nothing.
    await banner.play();
    expect(DesktopWebTrailerSurface.owner, same(banner));
    expect(made, hasLength(3));
    expect(made[2].html, 'banner');
    await full.dispose();
    expect(made[1].disposed, isFalse);
    expect(made[2].disposed, isFalse);

    await banner.dispose();
    expect(made[2].disposed, isTrue);
    expect(DesktopWebTrailerSurface.owner, isNull);
  });

  test('WebView2: each surface keeps its own view', () async {
    final (factory, made) = _factory();
    final banner = DesktopWebTrailerSurface('banner', factory);
    final full = DesktopWebTrailerSurface('full', factory);
    await banner.play();
    expect(made, hasLength(2));
    await full.dispose();
    expect(made[1].disposed, isTrue);
    expect(made[0].disposed, isFalse);
    await banner.dispose();
    expect(made[0].disposed, isTrue);
  });

  // BUG-270: WebKitGTK's view lies above Flutter, so nothing of it may show
  // before the video starts; a hidden view would not start it.
  testWidgets('the native view is a dot until the video plays', (t) async {
    final rects = <Map<Object?, Object?>>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(linuxTwitchWebViewChannel, (call) async {
      if (call.method == 'rect') {
        rects.add(call.arguments as Map<Object?, Object?>);
      }
      return call.method == 'available' || call.method == 'create'
          ? true
          : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(linuxTwitchWebViewChannel, null),
    );
    await registerDesktopTrailerEmbed(
      engine: TwitchEmbedEngine.webKitGtk,
      available: (_) async => true,
    );
    final view = TrailerPlatform.desktopWeb!(
      html: '',
      baseUrl: Uri.parse('https://example.org/'),
      onMessage: (_) {},
      onExternalLink: (_) {},
    );
    Future<void> show({required bool waiting, bool active = true}) async {
      await t.pumpWidget(
        TickerMode(
          enabled: active,
          child: Center(
            child: SizedBox(
              width: 400,
              height: 225,
              child: EmbedWaiting(
                waiting: waiting,
                child: Builder(builder: view.build),
              ),
            ),
          ),
        ),
      );
      await t.pump();
    }

    await show(waiting: true);
    expect(rects.last['visible'], isTrue);
    expect((rects.last['width'], rects.last['height']), (1, 1));
    await show(waiting: false);
    expect(rects.last['visible'], isTrue);
    expect((rects.last['width'], rects.last['height']), (400, 225));
    await show(waiting: false, active: false);
    expect(rects.last['visible'], isFalse);
    // Back on the page, not playing yet: WebKitGTK would not go on in a dot.
    await show(waiting: true);
    expect(rects.last['visible'], isTrue);
    expect((rects.last['width'], rects.last['height']), (400, 225));
    await t.pumpWidget(const SizedBox());
    view.dispose();
    await t.pump();
  });

  // BUG-299: a menu or a dialog of the root navigator leaves the page's own
  // route current; the native view would lie over it.
  testWidgets('the native view hides while a dialog is open', (t) async {
    final rects = <Map<Object?, Object?>>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(linuxTwitchWebViewChannel, (call) async {
      if (call.method == 'rect') {
        rects.add(call.arguments as Map<Object?, Object?>);
      }
      return call.method == 'available' || call.method == 'create'
          ? true
          : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(linuxTwitchWebViewChannel, null),
    );
    addTearDown(PopupRouteWatch.reset);
    await registerDesktopTrailerEmbed(
      engine: TwitchEmbedEngine.webKitGtk,
      available: (_) async => true,
    );
    final view = TrailerPlatform.desktopWeb!(
      html: '',
      baseUrl: Uri.parse('https://example.org/'),
      onMessage: (_) {},
      onExternalLink: (_) {},
    );
    // The page in a navigator of its own, as in a section of the app.
    await t.pumpWidget(
      MaterialApp(
        navigatorObservers: [PopupRouteWatch()],
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => EmbedWaiting(
              waiting: false,
              child: Builder(builder: view.build),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(rects.last['visible'], isTrue);
    final box = find.descendant(
      of: find.byType(EmbedWaiting),
      matching: find.byType(ColoredBox),
    );
    Color color() => t.widget<ColoredBox>(box).color;
    expect(color(), KColors.sunken);

    unawaited(
      showDialog<void>(
        context: t.element(find.byType(EmbedWaiting)),
        builder: (_) => const Dialog(child: Text('dialog')),
      ),
    );
    await t.pumpAndSettle();
    expect(rects.last['visible'], isFalse);
    // The picture of the frame shows meanwhile.
    expect(color(), Colors.transparent);

    Navigator.of(t.element(find.text('dialog'))).pop();
    await t.pumpAndSettle();
    expect(rects.last['visible'], isTrue);
    expect(color(), KColors.sunken);

    // A card over the page (a notice) is no route: the trailer steps
    // aside for it too.
    final overlay = OverlayEntry(
      builder: (_) => const FloatingCard(child: SizedBox()),
    );
    Overlay.of(t.element(find.byType(EmbedWaiting))).insert(overlay);
    await t.pumpAndSettle();
    expect(rects.last['visible'], isFalse);
    expect(color(), Colors.transparent);
    overlay.remove();
    await t.pumpAndSettle();
    expect(rects.last['visible'], isTrue);

    // The app goes away with a dialog open (another profile): nobody pops
    // it, and it must not cover the next page for good.
    unawaited(
      showDialog<void>(
        context: t.element(find.byType(EmbedWaiting)),
        builder: (_) => const Dialog(child: Text('dialog')),
      ),
    );
    await t.pumpAndSettle();
    expect(PopupRouteWatch.covers(null), isTrue);
    await t.pumpWidget(const SizedBox());
    expect(PopupRouteWatch.covers(null), isFalse);
    view.dispose();
    await t.pump();
  });

  // BUG-299: the page is scrolled, the native view above Flutter must not
  // hang over the rest of the window or outside it.
  testWidgets('the native view shows only what the page has not scrolled '
      'away', (t) async {
    t.view.physicalSize = const Size(800, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final rects = <Map<Object?, Object?>>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(linuxTwitchWebViewChannel, (call) async {
      if (call.method == 'rect') {
        rects.add(call.arguments as Map<Object?, Object?>);
      }
      return call.method == 'available' || call.method == 'create'
          ? true
          : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(linuxTwitchWebViewChannel, null),
    );
    await registerDesktopTrailerEmbed(
      engine: TwitchEmbedEngine.webKitGtk,
      available: (_) async => true,
    );
    final view = TrailerPlatform.desktopWeb!(
      html: '',
      baseUrl: Uri.parse('https://example.org/'),
      onMessage: (_) {},
      onExternalLink: (_) {},
    );
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Padding(
          // A bar above the list.
          padding: const EdgeInsets.only(top: 50),
          child: SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                SizedBox(
                  width: 400,
                  height: 225,
                  child: Builder(builder: view.build),
                ),
                const SizedBox(height: 2000),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump();
    (Object?, Object?, Object?, Object?) clip() => (
      rects.last['clipX'],
      rects.last['clipY'],
      rects.last['clipWidth'],
      rects.last['clipHeight'],
    );
    Future<void> to(double offset) async {
      scroll.jumpTo(offset);
      await t.pump();
      await t.pump();
    }

    expect(rects.last['visible'], isTrue);
    expect(clip(), (200, 50, 400, 225));

    // Partly away: the whole view keeps its size, a part of it is left.
    await to(100);
    expect(rects.last['visible'], isTrue);
    expect((rects.last['y'], rects.last['height']), (-50, 225));
    expect(clip(), (200, 50, 400, 125));

    await to(900);
    expect(rects.last['visible'], isFalse);

    await to(0);
    expect(rects.last['visible'], isTrue);
    expect(clip(), (200, 50, 400, 225));
    await t.pumpWidget(const SizedBox());
    view.dispose();
    await t.pump();
  });
}
