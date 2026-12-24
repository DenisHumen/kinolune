// SPDX-License-Identifier: MPL-2.0
//
// The official Twitch embed on Windows and Linux (TWI-029, ADR-0144).
// `webview_flutter` has no desktop implementation besides macOS, so:
//
// * Windows: Microsoft Edge WebView2 through `webview_windows`
//   (BSD-3-Clause), drawn into a Flutter texture. The page is served by
//   WebView2 itself from a temporary folder mapped to the project's HTTPS
//   host (`SetVirtualHostNameToFolderMapping`), so its origin is the
//   embed's `parent` and nothing is fetched from that host. Without the
//   WebView2 Runtime (old Windows 10 without Edge updates) the section
//   offers "Open on Twitch" and says what to install.
// * Linux: the system's WebKitGTK, opened at run time by `linux/runner`
//   (twitch_webview.cc) and laid over the Flutter view at the rectangle
//   this widget reports, cut to the part that is not scrolled away
//   (BUG-299). It is a native widget above Flutter, so it hides while
//   another route (a dialog) is on top.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_windows/webview_windows.dart';

import 'twitch_embed_screen.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/popup_route_watch.dart';

/// The page's error message: the screen shows "did not load" and retry.
final _errorMessage = jsonEncode({'event': 'error'}); // l10n-ignore

/// The WebView2 Runtime is installed (Windows).
Future<bool> windowsWebView2Available() async {
  try {
    return await WebviewController.getWebViewVersion() != null;
  } on Object catch (e) {
    debugPrint('WebView2 check failed: $e');
    return false;
  }
}

/// The embed in WebView2.
class WindowsTwitchSurface implements TwitchEmbedSurface {
  WindowsTwitchSurface({
    required this.html,
    required this.baseUrl,
    required this.onMessage,
    required this.onExternalLink,
    this.onFullscreen,
    this.onBack,
  }) {
    unawaited(_init());
  }

  final String html;
  final Uri baseUrl;
  final void Function(String message) onMessage;
  final void Function(Uri url) onExternalLink;
  final void Function(bool fullscreen)? onFullscreen;
  final VoidCallback? onBack;

  /// WebView2 lets a video with sound start only after a click inside the
  /// page; here the click was on our own button (BUG-139). Set once, before
  /// the first view.
  static Future<void>? _environment;

  static Future<void> _prepareEnvironment() => _environment ??=
      WebviewController.initializeEnvironment(
        additionalArguments:
            '--autoplay-policy=no-user-gesture-required', // l10n-ignore
      ).catchError((Object e) {
        // Without it the page still opens and waits for a click.
        debugPrint('WebView2 environment: $e');
      });

  final _controller = WebviewController();
  final _subscriptions = <StreamSubscription<Object?>>[];
  Directory? _folder;
  var _disposed = false;

  /// WebView2 serves mapped files by extension: the page is an `.html`.
  late final Uri _pageUrl = baseUrl.replace(
    path: '${baseUrl.path}.html', // l10n-ignore
  );

  Future<void> _init() async {
    try {
      await _prepareEnvironment();
      if (_disposed) return;
      await _controller.initialize();
      if (_disposed) return;
      final folder = await Directory.systemTemp.createTemp('kinolune-twitch-');
      _folder = folder;
      final file = File(
        [folder.path, ..._pageUrl.pathSegments].join(Platform.pathSeparator),
      );
      await file.parent.create(recursive: true);
      await file.writeAsString(html);
      await _controller.addVirtualHostNameMapping(
        baseUrl.host,
        folder.path,
        WebviewHostResourceAccessKind.allow,
      );
      // Links that open a window (the Twitch logo) stay out: "Open on
      // Twitch" is in the bar.
      await _controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await _controller.setBackgroundColor(KColors.sunken);
      _subscriptions
        ..add(
          _controller.webMessage.listen((m) {
            if (m is String) onMessage(m);
          }, onError: (Object _) {}),
        )
        ..add(
          _controller.containsFullScreenElementChanged.listen((on) {
            // WebView2 fills itself; the screen makes the window follow.
            onFullscreen?.call(on);
          }),
        )
        ..add(_controller.url.listen(_onUrl))
        ..add(_controller.onLoadError.listen((_) => onMessage(_errorMessage)));
      if (_disposed) return;
      await _controller.loadUrl(_pageUrl.toString());
    } on Object catch (e) {
      debugPrint('Twitch embed (WebView2) failed: $e');
      if (!_disposed) onMessage(_errorMessage);
    }
  }

  /// The page left its URL (a link with target=_top): the link goes to
  /// the browser, the page comes back.
  void _onUrl(String url) {
    if (url == _pageUrl.toString() || url.startsWith('about:')) return;
    final uri = Uri.tryParse(url);
    if (uri != null && uri.scheme == 'https') onExternalLink(uri);
    unawaited(_controller.loadUrl(_pageUrl.toString()));
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<WebviewValue>(
    valueListenable: _controller,
    builder: (context, value, _) => value.isInitialized
        ? Webview(_controller)
        : ColoredBox(color: KColors.sunken, child: SizedBox.expand()),
  );

  @override
  Future<void> runJavaScript(String script) async {
    if (_disposed || !_controller.value.isInitialized) return;
    await _controller.executeScript(script);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subscriptions) {
      unawaited(s.cancel());
    }
    unawaited(_controller.dispose());
    final folder = _folder;
    if (folder != null) {
      unawaited(
        folder.delete(recursive: true).then((_) {}, onError: (Object _) {}),
      );
    }
  }
}

/// The channel of `linux/runner/twitch_webview.cc`.
const linuxTwitchWebViewChannel = MethodChannel(
  'app.kinolune/twitch_webview', // l10n-ignore
);

/// WebKitGTK can be opened (Linux).
Future<bool> linuxWebKitAvailable() async {
  try {
    return await linuxTwitchWebViewChannel.invokeMethod<bool>('available') ??
        false;
  } on Object catch (e) {
    debugPrint('WebKitGTK check failed: $e');
    return false;
  }
}

/// The embed in the runner's WebKitGTK view. One at a time: the runner
/// keeps a single web view.
class LinuxTwitchSurface implements TwitchEmbedSurface {
  LinuxTwitchSurface({
    required String html,
    required Uri baseUrl,
    required this.onMessage,
    required this.onExternalLink,
    this.onFullscreen,
    this.onBack,
  }) {
    _channel.setMethodCallHandler(_onCall);
    unawaited(_create(html, baseUrl));
  }

  final void Function(String message) onMessage;
  final void Function(Uri url) onExternalLink;
  final void Function(bool fullscreen)? onFullscreen;
  final VoidCallback? onBack;
  final _channel = linuxTwitchWebViewChannel;
  var _disposed = false;
  Rect? _rect;
  Rect _clip = Rect.zero;
  var _visible = false;

  /// Its video has started once: see [EmbedWaiting].
  var _started = false;

  Future<void> _create(String html, Uri baseUrl) async {
    try {
      final ok = await _channel.invokeMethod<bool>('create', {
        'html': html,
        'baseUrl': baseUrl.toString(),
      });
      if (ok != true) throw StateError('no WebKitGTK');
      if (_disposed) {
        await _channel.invokeMethod<void>('dispose');
        return;
      }
      // The rectangle may have come before the view.
      final rect = _rect;
      if (rect != null) await _sendRect(rect, _clip, _visible);
    } on Object catch (e) {
      debugPrint('Twitch embed (WebKitGTK) failed: $e');
      if (!_disposed) onMessage(_errorMessage);
    }
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (_disposed) return null;
    switch (call.method) {
      case 'message':
        onMessage(call.arguments as String);
      case 'external':
        final url = Uri.tryParse(call.arguments as String);
        if (url != null) onExternalLink(url);
      case 'fullscreen':
        onFullscreen?.call(call.arguments == true);
      case 'back':
        onBack?.call();
      case 'failed':
        onMessage(_errorMessage);
    }
    return null;
  }

  Future<void> _sendRect(Rect rect, Rect clip, bool visible) =>
      _channel.invokeMethod<void>('rect', {
        'x': rect.left,
        'y': rect.top,
        'width': rect.width,
        'height': rect.height,
        'clipX': clip.left,
        'clipY': clip.top,
        'clipWidth': clip.width,
        'clipHeight': clip.height,
        'visible': visible,
      });

  /// Puts the view at [rect]; only its part inside [clip] is on screen.
  void _place(Rect rect, Rect clip, bool visible) {
    final part = rect.overlaps(clip) ? rect.intersect(clip) : Rect.zero;
    final shown = visible && !part.isEmpty;
    if (_disposed || (rect == _rect && part == _clip && shown == _visible)) {
      return;
    }
    _rect = rect;
    _clip = part;
    _visible = shown;
    unawaited(_sendRect(rect, part, shown).catchError((Object _) {}));
  }

  @override
  Widget build(BuildContext context) => _NativeViewport(surface: this);

  @override
  Future<void> runJavaScript(String script) async {
    if (_disposed) return;
    await _channel.invokeMethod<void>('runJavaScript', {'script': script});
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _channel.setMethodCallHandler(null);
    unawaited(_channel.invokeMethod<void>('dispose').catchError((Object _) {}));
  }
}

/// Dialogs open over the embed screen. They may belong to another
/// navigator (the root one), which leaves the screen's route current, so
/// the screen counts them here and the native view hides while any is
/// open.
final twitchEmbedCovered = ValueNotifier<int>(0);

/// The web view below is not to be seen yet: a trailer whose video has not
/// started (BUG-270). Other systems draw the view into Flutter and make it
/// transparent; WebKitGTK's own view above Flutter shrinks to a dot, as a
/// hidden one would not start the video. Only until the first start: a
/// video that ran at full size does not go on in a dot.
class EmbedWaiting extends InheritedWidget {
  const EmbedWaiting({super.key, required this.waiting, required super.child});

  final bool waiting;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<EmbedWaiting>()?.waiting ??
      false;

  @override
  bool updateShouldNotify(EmbedWaiting oldWidget) =>
      waiting != oldWidget.waiting;
}

/// A black box whose place on screen the native view takes; the view
/// shows only while this route is the top one and no dialog or menu is
/// open.
class _NativeViewport extends StatefulWidget {
  const _NativeViewport({required this.surface});

  final LinuxTwitchSurface surface;

  @override
  State<_NativeViewport> createState() => _NativeViewportState();
}

class _NativeViewportState extends State<_NativeViewport> {
  var _routeShown = true;
  var _waiting = false;
  Rect _rect = Rect.zero;
  Rect _clip = Rect.zero;

  ModalRoute<Object?>? _route;

  /// In a trailer's frame, which has a picture under the player.
  var _overPicture = false;

  bool get _covered =>
      twitchEmbedCovered.value > 0 ||
      PopupRouteWatch.covers(_route) ||
      // A stream or a full-screen trailer goes on under a card.
      (_overPicture && FloatingCard.shown.value > 0);

  bool get _shown => _routeShown && !_covered;

  @override
  void initState() {
    super.initState();
    twitchEmbedCovered.addListener(_coverChanged);
    PopupRouteWatch.open.addListener(_coverChanged);
    FloatingCard.shown.addListener(_coverChanged);
  }

  void _coverChanged() {
    _place();
    setState(() {});
  }

  void _place() {
    final surface = widget.surface;
    if (!_waiting) surface._started = true;
    surface._place(
      surface._started ? _rect : _rect.topLeft & const Size.square(1),
      _clip,
      _shown,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _routeShown =
        (_route?.isCurrent ?? true) && TickerMode.valuesOf(context).enabled;
    _waiting = EmbedWaiting.of(context);
    _overPicture =
        context.getInheritedWidgetOfExactType<EmbedWaiting>() != null;
    _place();
  }

  @override
  void dispose() {
    twitchEmbedCovered.removeListener(_coverChanged);
    PopupRouteWatch.open.removeListener(_coverChanged);
    FloatingCard.shown.removeListener(_coverChanged);
    widget.surface._place(Rect.zero, Rect.zero, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _RectReporter(
    onRect: (rect, clip) {
      _rect = rect;
      _clip = clip;
      _place();
    },
    child: ColoredBox(
      color: _covered && _overPicture ? Colors.transparent : KColors.sunken,
      child: const SizedBox.expand(),
    ),
  );
}

/// Reports its rectangle in the window, and what of the window is left for
/// it by the lists and clips around, after every frame. A route's
/// slide or fade moves it by a transform without painting it again, so it
/// checks after each frame the app draws (no extra frames).
class _RectReporter extends SingleChildRenderObjectWidget {
  const _RectReporter({required this.onRect, super.child});

  final void Function(Rect rect, Rect clip) onRect;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRectReporter(onRect);

  @override
  void updateRenderObject(BuildContext context, _RenderRectReporter render) =>
      render.onRect = onRect;
}

class _RenderRectReporter extends RenderProxyBox {
  _RenderRectReporter(this.onRect);

  void Function(Rect rect, Rect clip) onRect;
  var _watching = false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_watching) return;
    _watching = true;
    SchedulerBinding.instance.addPostFrameCallback(_afterFrame);
  }

  /// BUG-299: a page scrolled the box partly or wholly out of its list; the
  /// native view would hang there, even outside the window.
  Rect _clipInWindow() {
    var clip = Rect.largest;
    RenderObject child = this;
    for (var p = parent; p != null; p = p.parent) {
      final own = p is RenderView
          ? Offset.zero & p.size
          : p.describeApproximatePaintClip(child);
      if (own != null) {
        final inWindow = p is RenderView
            ? own
            : MatrixUtils.transformRect(p.getTransformTo(null), own);
        if (!clip.overlaps(inWindow)) return Rect.zero;
        clip = clip.intersect(inWindow);
      }
      child = p;
    }
    return clip;
  }

  void _afterFrame(Duration _) {
    if (!attached) {
      _watching = false;
      return;
    }
    // With the scale of the TV mode (TV-005).
    if (hasSize) {
      onRect(
        MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size),
        _clipInWindow(),
      );
    }
    SchedulerBinding.instance.addPostFrameCallback(_afterFrame);
  }
}
