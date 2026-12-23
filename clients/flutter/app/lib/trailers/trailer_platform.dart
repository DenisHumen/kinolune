// SPDX-License-Identifier: MPL-2.0
//
// What trailers need from the platform (UI-036, ADR-0100): a surface that
// plays one (our player for own and server files; the official embedded
// player of YouTube or Vimeo in a WebView for TMDB videos), whether Battery
// Saver is on, whether the network is mobile data, and opening a link the
// user pressed in the player. UI-054: on Linux and
// Windows the web view of the Twitch embed (TWI-029, ADR-0144: WebView2,
// the system's WebKitGTK) plays the same page, once its runtime is found
// ([registerDesktopTrailerEmbed]); without it no online video is offered.
// Tests replace [TrailerPlatform.instance].
//
// YouTube plays only through its IFrame API from `youtube-nocookie.com`:
// the page gets the video id from TMDB and nothing else; no stream is ever
// downloaded or extracted (YouTube terms). The policies of the YouTube API
// forbid drawing anything over the embedded player, so the banner gives an
// online video its own frame that nothing covers (trailer_banner.dart).

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show PlayerEngine, PlayerEngineFactory, QueueRepeat;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../integration/library.dart' show Trailer, TrailerSource;
import '../screens/twitch/twitch_embed_screen.dart'
    show
        TwitchEmbedSurface,
        TwitchEmbedSurfaceFactory,
        twitchEmbedEngine,
        twitchEmbedRuntimeAvailable,
        twitchEmbedSurfaceFor,
        webViewBackgroundSupported;
import '../offline/network_watch.dart' show offlineNetworkOf;
import '../offline/offline_downloads.dart' show OfflineNetwork;
import '../services/external_links.dart';
import '../twitch/twitch_embed.dart' show TwitchEmbedEngine, twitchEmbedParent;
import '../theme/kinolune_theme.dart';

/// A playing trailer: the banner's muted preview or the full screen.
abstract class TrailerSurface {
  Widget build(BuildContext context);

  /// The video shows frames: the backdrop may fade out.
  ValueListenable<bool> get showing;

  /// The video cannot play (removed, blocked, no network).
  ValueListenable<bool> get failed;

  /// With [failed]: the site does not play this video in its embedded
  /// player at all (removed, private, embedding forbidden); another video
  /// may (UI-036).
  bool get refused;

  /// A video that does not loop has played to its end (BUG-203).
  ValueListenable<bool> get ended;

  Future<void> play();
  Future<void> pause();

  /// Sound of a banner that started without it (BUG-203).
  Future<void> setMuted(bool muted);
  Future<void> dispose();
}

/// Platform services of trailers; [instance] is replaced in tests.
class TrailerPlatform {
  static TrailerPlatform instance = TrailerPlatform();

  /// UI-054: the desktop web view (WebView2, WebKitGTK) once its runtime
  /// was found at start; null: none here.
  static TwitchEmbedSurfaceFactory? desktopWeb;

  /// WebKitGTK has one native view for the whole window: the banner's and
  /// the full screen's surfaces take turns ([DesktopWebTrailerSurface]).
  static bool desktopWebExclusive = false;

  /// A WebView for the official embedded players exists here
  /// (`webview_flutter`: Android, iOS, macOS; UI-054: WebView2 and
  /// WebKitGTK when installed).
  bool get webEmbed =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isIOS ||
          Platform.isMacOS ||
          desktopWeb != null);

  /// Android Battery Saver is on; false elsewhere or when unknown.
  Future<bool> powerSaving() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      return await const MethodChannel('app.kinolune/device')
              .invokeMethod<bool>('powerSaveMode') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// The device is on mobile data only.
  /// QA-016: in a guarded zone, as in `listenConnectivity` — without a
  /// system D-Bus the Linux plugin throws outside the returned future.
  Future<bool> metered() {
    final done = Completer<bool>();
    runZonedGuarded(
      () async {
        final r = await Connectivity().checkConnectivity();
        if (!done.isCompleted) {
          done.complete(offlineNetworkOf(r) == OfflineNetwork.metered);
        }
      },
      (_, _) {
        if (!done.isCompleted) done.complete(false);
      },
    );
    return done.future;
  }

  /// A surface for [trailer], or null when this platform cannot play it
  /// in the app (an online video without a WebView). [muted] and [loop]
  /// for the banner; the full screen has sound and controls.
  TrailerSurface? surface(
    Trailer trailer, {
    required bool muted,
    required bool loop,
    required PlayerEngineFactory engines,
    String language = 'en',
  }) {
    final uri = trailer.playbackUri;
    if (uri != null) {
      return EngineTrailerSurface(uri, engines, muted: muted, loop: loop);
    }
    final key = trailer.videoKey;
    if (!trailer.source.online || key == null || !webEmbed) return null;
    final html = trailerEmbedHtml(
      trailer.source,
      key,
      muted: muted,
      loop: loop,
      language: language,
    );
    final desktop = desktopWeb;
    if (desktop != null) {
      return DesktopWebTrailerSurface(
        html,
        desktop,
        exclusive: desktopWebExclusive,
      );
    }
    return WebTrailerSurface(html);
  }

  /// Opens the video's page in the site's app or the browser.
  Future<bool> openExternal(Uri url) => openExternalLink(url);
}

/// An own or server trailer in our player (media_kit, ADR-0012).
class EngineTrailerSurface implements TrailerSurface {
  EngineTrailerSurface(
    this.uri,
    PlayerEngineFactory engines, {
    required this.muted,
    required this.loop,
  }) : _engine = engines(video: true) {
    _engine.state.addListener(_onState);
    _ready = _open();
  }

  final String uri;
  final bool muted;
  final bool loop;
  final PlayerEngine _engine;

  @override
  bool get refused => false;
  late final Future<void> _ready;
  bool _disposed = false;

  @override
  final ValueNotifier<bool> showing = ValueNotifier(false);
  @override
  final ValueNotifier<bool> failed = ValueNotifier(false);
  @override
  final ValueNotifier<bool> ended = ValueNotifier(false);

  Future<void> _open() async {
    try {
      if (muted) await _engine.setVolume(0);
      if (loop) await _engine.setRepeat(QueueRepeat.one);
      await _engine.open([uri], play: false, autoLoadSubtitles: false);
    } catch (e) {
      debugPrint('Trailer not opened: $e');
      failed.value = true;
    }
  }

  void _onState() {
    final s = _engine.state.value;
    if (s.error != null) failed.value = true;
    // A quiet fade before the end of each loop.
    final left = s.duration - s.position;
    final ending =
        s.duration > Duration.zero && left < const Duration(milliseconds: 900);
    showing.value = s.playing && s.position > Duration.zero && !ending;
    if (ending && !loop) ended.value = true;
  }

  @override
  Widget build(BuildContext context) =>
      _engine.buildVideo(context, fit: BoxFit.cover);

  @override
  Future<void> play() async {
    await _ready;
    if (!_disposed) await _engine.play();
  }

  @override
  Future<void> pause() async {
    await _ready;
    if (!_disposed) await _engine.pause();
  }

  @override
  Future<void> setMuted(bool muted) async {
    await _ready;
    if (!_disposed) await _engine.setVolume(muted ? 0 : 100);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _engine.state.removeListener(_onState);
    await _engine.dispose();
  }
}

/// Name of the JavaScript channel of the embed page.
const trailerEmbedChannel = 'KinoluneTrailer'; // l10n-ignore

/// The origin the embed page is loaded with (the project's HTTPS site, as
/// for the Twitch embed): YouTube's player wants a referrer; nothing is
/// fetched from that site.
Uri trailerEmbedBaseUrl() =>
    Uri.parse('https://$twitchEmbedParent/kinolune/trailer'); // l10n-ignore

/// The embed page of an online trailer: the YouTube IFrame API with the
/// `youtube-nocookie.com` host, or the Vimeo player. [key] is the id the
/// core validated; it is JSON-encoded into the page anyway.
String trailerEmbedHtml(
  TrailerSource site,
  String key, {
  required bool muted,
  required bool loop,
  String language = 'en',
}) {
  final options = jsonEncode({
    'site': site.name,
    'key': key,
    'muted': muted,
    'loop': loop,
    'controls': !muted,
    'language': language,
    'origin': trailerEmbedBaseUrl().origin,
  }).replaceAll('<', r'\u003c');
  return _page.replaceFirst('/*OPTIONS*/null', options);
}

// Events go to Dart as plain words: ready, playing, paused, ended, error,
// refused (this video never plays embedded: YouTube's errors 2, 100, 101
// and 150).
const _page = r'''<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="referrer" content="strict-origin-when-cross-origin">
<style>html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}
#player,iframe{position:absolute;top:0;left:0;width:100%;height:100%;border:0}</style>
</head><body><div id="player"></div>
<script>
(function () {
  var o = /*OPTIONS*/null;
  var player = null;
  // The banner's muted video is wanted: a pause of the player itself (a
  // slow start, the end of the loop) is followed by another play, so its
  // paused screen with buttons does not stay on the page.
  var want = true;
  // The desktop web views of TWI-029 name their channel KinoluneEmbed.
  function post(m) {
    try { KinoluneTrailer.postMessage(m); return; } catch (e) {}
    try { KinoluneEmbed.postMessage(m); } catch (e) {}
  }
  if (o.site === 'vimeo') {
    var f = document.createElement('iframe');
    var q = 'autoplay=1&dnt=1&title=0&byline=0&portrait=0' +
      (o.muted ? (o.loop ? '&muted=1&background=1' : '&muted=1&controls=0') : '') +
      (o.loop ? '&loop=1' : '');
    f.src = 'https://player.vimeo.com/video/' + encodeURIComponent(o.key) + '?' + q;
    f.allow = 'autoplay; fullscreen; picture-in-picture';
    document.getElementById('player').replaceWith(f);
    f.onload = function () {
      f.contentWindow.postMessage('{"method":"addEventListener","value":"ended"}', '*');
      post('ready'); post('playing');
    };
    window.addEventListener('message', function (e) {
      if (e.source !== f.contentWindow) return;
      var m = e.data;
      try { if (typeof m === 'string') m = JSON.parse(m); } catch (x) { return; }
      if (m && (m.event === 'ended' || m.event === 'finish')) post('ended');
    });
    window.kinolune = {
      play: function () { f.contentWindow.postMessage('{"method":"play"}', '*'); },
      pause: function () { f.contentWindow.postMessage('{"method":"pause"}', '*'); },
      mute: function (m) {
        f.contentWindow.postMessage('{"method":"setMuted","value":' + !!m + '}', '*');
      }
    };
    return;
  }
  window.onYouTubeIframeAPIReady = function () {
    player = new YT.Player('player', {
      host: 'https://www.youtube-nocookie.com',
      videoId: o.key,
      playerVars: {
        autoplay: 1, mute: o.muted ? 1 : 0, controls: o.controls ? 1 : 0,
        loop: o.loop ? 1 : 0, playlist: o.key, playsinline: 1, rel: 0,
        iv_load_policy: 3, fs: 0, disablekb: o.controls ? 0 : 1,
        hl: o.language, origin: o.origin
      },
      events: {
        onReady: function (e) {
          if (o.muted) e.target.mute();
          if (want) e.target.playVideo();
          post('ready');
        },
        onStateChange: function (e) {
          if (e.data === 1) post('playing');
          // Loading on the way shows the site's own screen too.
          else if (e.data === 2 || e.data === 3) post('paused');
          else if (e.data === 0) { if (!o.loop) want = false; post('ended'); }
          if (o.muted && want && (e.data === 0 || e.data === 2)) {
            setTimeout(function () {
              if (!want) return;
              if (e.data === 0) player.seekTo(0);
              player.playVideo();
            }, 400);
          }
        },
        onError: function (e) {
          post([2, 100, 101, 150].indexOf(e.data) < 0 ? 'error' : 'refused');
        }
      }
    });
  };
  var s = document.createElement('script');
  s.src = 'https://www.youtube.com/iframe_api';
  s.onerror = function () { post('error'); };
  document.head.appendChild(s);
  window.kinolune = {
    play: function () { want = true; if (player && player.playVideo) player.playVideo(); },
    pause: function () { want = false; if (player && player.pauseVideo) player.pauseVideo(); },
    mute: function (m) {
      if (!player || !player.mute) return;
      if (m) player.mute(); else { player.unMute(); player.setVolume(100); }
    }
  };
})();
</script></body></html>''';

/// A TMDB video in the official embedded player of its site.
class WebTrailerSurface implements TrailerSurface {
  WebTrailerSurface(String html) {
    UserPress.watch();
    final PlatformWebViewControllerCreationParams params =
        WebViewPlatform.instance is WebKitWebViewPlatform
        ? WebKitWebViewControllerCreationParams(
            allowsInlineMediaPlayback: true,
            mediaTypesRequiringUserAction: const {},
          )
        : const PlatformWebViewControllerCreationParams();
    _controller = WebViewController.fromPlatformCreationParams(params);
    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(platform.setMediaPlaybackRequiresUserGesture(false));
    }
    final base = trailerEmbedBaseUrl().toString();
    unawaited(_controller.setJavaScriptMode(JavaScriptMode.unrestricted));
    // BUG-129: WKWebView on macOS throws from this call itself.
    if (webViewBackgroundSupported(defaultTargetPlatform)) {
      unawaited(_controller.setBackgroundColor(KColors.sunken));
    }
    unawaited(
      _controller.addJavaScriptChannel(
        trailerEmbedChannel,
        onMessageReceived: (m) => handle(m.message),
      ),
    );
    unawaited(
      _controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            // The players load in iframes; a link out of them (the
            // YouTube logo) opens in the site's app or the browser.
            if (!request.isMainFrame || request.url == base) {
              return NavigationDecision.navigate;
            }
            openTrailerLink(Uri.tryParse(request.url));
            return NavigationDecision.prevent;
          },
        ),
      ),
    );
    unawaited(_controller.loadHtmlString(html, baseUrl: base));
  }

  late final WebViewController _controller;
  bool _refused = false;

  @override
  bool get refused => _refused;

  @override
  final ValueNotifier<bool> showing = ValueNotifier(false);
  @override
  final ValueNotifier<bool> failed = ValueNotifier(false);
  @override
  final ValueNotifier<bool> ended = ValueNotifier(false);

  /// A message of the page.
  @visibleForTesting
  void handle(String message) {
    switch (message) {
      case 'playing':
        showing.value = true;
      case 'paused':
        showing.value = false;
      case 'ended':
        showing.value = false;
        ended.value = true;
      case 'refused':
        _refused = true;
        showing.value = false;
        failed.value = true;
      case 'error':
        failed.value = true;
        showing.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => WebViewWidget(controller: _controller);

  Future<void> _run(String js) async {
    try {
      await _controller.runJavaScript(js);
    } catch (_) {
      // The page is not ready yet: it starts by itself.
    }
  }

  @override
  Future<void> play() => _run('window.kinolune && window.kinolune.play()');

  @override
  Future<void> pause() => _run('window.kinolune && window.kinolune.pause()');

  @override
  Future<void> setMuted(bool muted) =>
      _run('window.kinolune && window.kinolune.mute($muted)');

  @override
  Future<void> dispose() => pause();
}

/// The user's last press in the app's window: what tells the YouTube logo
/// or «Watch on YouTube» from a page that leaves by itself (UI-036).
class UserPress {
  static DateTime? _last;
  static bool _listening = false;

  /// Longest time from the press to the navigation it causes.
  static const window = Duration(seconds: 2);

  /// Starts to watch; call before the player is on the page.
  static void watch() {
    if (_listening) return;
    _listening = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e is PointerDownEvent || e is PointerUpEvent) _last = clock();
    });
  }

  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  /// The user pressed just now.
  static bool get recent {
    final last = _last;
    return last != null && clock().difference(last).abs() <= window;
  }
}

/// A link out of an embedded player: only the user's own press opens it, in
/// the site's app or the browser. The end screen and redirects stay put.
/// On a Mac the web view takes the mouse before Flutter sees it, so there
/// every link counts as pressed.
void openTrailerLink(Uri? url, {bool pressed = false}) {
  if (url == null || url.scheme != 'https') return;
  if (!pressed &&
      defaultTargetPlatform != TargetPlatform.macOS &&
      !UserPress.recent) {
    debugPrint('Trailer page left by itself: stopped');
    return;
  }
  unawaited(TrailerPlatform.instance.openExternal(url));
}

/// Whether [t] plays inside the app here: a file (ours or a server's), or
/// an online video where a web view for its official player exists.
/// UI-054 (UI-036, 2026-11-25): an online video is never sent to the
/// browser or the site's app instead — without a web view it is not
/// offered.
bool trailerPlayableHere(Trailer t, TrailerPlatform platform) =>
    t.playbackUri != null ||
    (t.source.online && t.videoKey != null && platform.webEmbed);

/// Finds the desktop web view runtime (UI-054) once, at start: WebView2
/// on Windows, WebKitGTK on Linux. Without it trailers stay as before:
/// the "live" backdrop, no online video.
Future<void> registerDesktopTrailerEmbed({
  TwitchEmbedEngine? engine,
  Future<bool> Function(TwitchEmbedEngine engine)? available,
}) async {
  final e = engine ?? twitchEmbedEngine;
  if (e == null ||
      (e != TwitchEmbedEngine.webView2 && e != TwitchEmbedEngine.webKitGtk)) {
    return;
  }
  var ok = false;
  try {
    ok = await (available ?? twitchEmbedRuntimeAvailable)(e);
  } catch (error) {
    debugPrint('Trailer web view runtime check failed: $error');
  }
  TrailerPlatform.desktopWeb = ok ? twitchEmbedSurfaceFor(e) : null;
  TrailerPlatform.desktopWebExclusive = e == TwitchEmbedEngine.webKitGtk;
}

/// A TMDB video in the desktop web view (UI-054). With [exclusive] (one
/// native view per window, WebKitGTK) the newest surface that plays holds
/// the view; an older one gives it up without closing it and takes it
/// back on its next [play] (the banner after the full screen).
class DesktopWebTrailerSurface implements TrailerSurface {
  DesktopWebTrailerSurface(
    this._html,
    this._factory, {
    this.exclusive = false,
  }) {
    UserPress.watch();
    _acquire();
  }

  final String _html;
  final TwitchEmbedSurfaceFactory _factory;
  final bool exclusive;

  static DesktopWebTrailerSurface? _owner;

  final _inner = ValueNotifier<TwitchEmbedSurface?>(null);
  var _disposed = false;
  bool _refused = false;

  @override
  bool get refused => _refused;

  @override
  final ValueNotifier<bool> showing = ValueNotifier(false);
  @override
  final ValueNotifier<bool> failed = ValueNotifier(false);
  @override
  final ValueNotifier<bool> ended = ValueNotifier(false);

  /// Who holds the one native view (tests).
  @visibleForTesting
  static DesktopWebTrailerSurface? get owner => _owner;

  void _acquire() {
    if (_disposed) return;
    if (exclusive) {
      final previous = _owner;
      if (identical(previous, this) && _inner.value != null) return;
      // The previous holder lets go without closing the view we reuse.
      previous?._release();
      _owner = this;
    } else if (_inner.value != null) {
      return;
    }
    showing.value = false;
    _inner.value = _factory(
      html: _html,
      baseUrl: trailerEmbedBaseUrl(),
      onMessage: handle,
      onExternalLink: (url) {
        // WebKitGTK reports the user's own clicks only, and its view takes
        // them before Flutter sees them.
        openTrailerLink(url, pressed: exclusive);
      },
    );
  }

  void _release() {
    _inner.value = null;
    showing.value = false;
  }

  /// A message of the page.
  @visibleForTesting
  void handle(String message) {
    switch (message) {
      case 'playing':
        showing.value = true;
      case 'paused':
        showing.value = false;
      case 'ended':
        showing.value = false;
        ended.value = true;
      case 'refused':
        _refused = true;
        showing.value = false;
        failed.value = true;
      case 'error':
        failed.value = true;
        showing.value = false;
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _inner,
    builder: (context, inner, _) =>
        inner == null ? const SizedBox.expand() : inner.build(context),
  );

  Future<void> _run(String js) async {
    try {
      await _inner.value?.runJavaScript(js);
    } catch (_) {
      // The page is not ready yet: it starts by itself.
    }
  }

  @override
  Future<void> play() async {
    if (exclusive && !identical(_owner, this)) _acquire();
    await _run('window.kinolune && window.kinolune.play()');
  }

  @override
  Future<void> pause() => _run('window.kinolune && window.kinolune.pause()');

  @override
  Future<void> setMuted(bool muted) =>
      _run('window.kinolune && window.kinolune.mute($muted)');

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final inner = _inner.value;
    _inner.value = null;
    // Closing the native view is only for its holder.
    if (!exclusive || identical(_owner, this)) {
      inner?.dispose();
      if (identical(_owner, this)) _owner = null;
    }
  }
}
