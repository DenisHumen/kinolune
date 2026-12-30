// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../engine/player_engine.dart';

/// What the open video gains from a window of its own (PLAY-DSK-003).
enum VideoWindowUse {
  /// SDR: nothing.
  none,

  /// HDR10 or HLG: its real brightness, where the monitor shows HDR.
  hdr,

  /// Dolby Vision profile 5: its real colours on any monitor. The texture has
  /// them wrong, red as purple and green as orange: its renderer does not know
  /// the profile, and there is no other layer to show.
  always;

  /// By libmpv's `video-params/gamma` and the profile of the track.
  static VideoWindowUse of(String gamma, String dolbyVisionProfile) =>
      dolbyVisionProfile == '5'
      ? always
      : gamma == 'pq' || gamma == 'hlg'
      ? hdr
      : none;
}

/// What mpv says about an output it could not open in the window (no graphics
/// card for Vulkan, say) is not about the film: it goes on in the texture.
class WindowTrial {
  bool _output = false;
  bool _summary = false;

  void begin() => _output = _summary = true;

  /// The window works: from now on its errors are real.
  void succeeded() => _output = _summary = false;

  /// Whether the line is about the failed try. The messages come later than
  /// the answer. The player's own summary comes once; a second one is about
  /// the texture.
  bool covers({required String prefix, required String text}) {
    if (prefix.startsWith('vo/gpu')) return _output;
    if (!_summary || !text.contains('video_out (--vo)')) return false;
    _summary = false;
    return true;
  }
}

/// An engine that can draw its video into a window of the system instead of
/// a Flutter texture (PLAY-DSK-003): the texture is 8-bit SDR on every
/// desktop.
abstract interface class NativeVideoEngine {
  /// For the open video.
  ValueListenable<VideoWindowUse> get windowUse;

  /// Draws into [target] from now on, false when it could not. The engine
  /// calls [NativeVideoTarget.close] itself if it is disposed meanwhile.
  Future<bool> showInWindow(NativeVideoTarget target);

  /// Draws into the Flutter texture again.
  Future<void> showInTexture();
}

/// The system window a [NativeVideoEngine] draws into, below the app's.
abstract interface class NativeVideoTarget {
  int get handle;

  /// Moves the picture to [rect], in pixels of the app's window.
  void place(Rect rect);
  Future<void> close();
}

/// HDR on the desktop (PLAY-DSK-003, `app.kinolune/video_window`): an HDR film
/// goes to a window under the app's one (on macOS a layer under the Flutter
/// view, on Linux a Wayland surface under the window) with the brightness of
/// the film; the controls stay on top. The system side says when (`hdr`): on
/// Windows while the app fills a monitor that shows HDR, on macOS and Linux on
/// any display that can, in a window as well. Under X11 `open` answers 0.
/// Otherwise libmpv maps the film to SDR in the texture, as everywhere. Dolby
/// Vision profile 5 always has the window ([VideoWindowUse.always]).
class HdrWindow with WidgetsBindingObserver {
  HdrWindow({
    MethodChannel? channel,
    bool? enabled,
    this.settle = const Duration(milliseconds: 400),
  }) : _channel = channel ?? const MethodChannel(channelName),
       enabled = enabled ?? available {
    if (!this.enabled) return;
    WidgetsBinding.instance.addObserver(this);
    _later(_all.lastOrNull);
    _all.add(this);
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'changed') return;
      _later(_all.lastOrNull);
    });
  }

  /// The players on screen: a file opened from outside comes on top of the
  /// film that plays. There is one window, and it is the top one's.
  static final List<HdrWindow> _all = [];

  /// The change under way. One at a time, whichever player it is.
  static Future<void>? _busy;

  static const channelName = 'app.kinolune/video_window';

  static bool get available =>
      !kIsWeb &&
      (Platform.isWindows || Platform.isMacOS || Platform.isLinux) &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  final MethodChannel _channel;
  final bool enabled;

  /// How long the window must stay as it is before it is looked at.
  final Duration settle;

  NativeVideoEngine? _engine;
  Timer? _timer;
  int _handle = 0;
  bool _open = false;
  bool _closed = false;

  /// Wraps [base] so that its video engine is followed.
  PlayerEngineFactory wrap(PlayerEngineFactory base) => ({bool video = true}) {
    final engine = base(video: video);
    if (enabled && video && engine is NativeVideoEngine) {
      final native = engine as NativeVideoEngine;
      _engine = native;
      native.windowUse.addListener(_changed);
    }
    return engine;
  };

  @override
  void didChangeMetrics() => _changed();

  void _changed() => _later(this);

  static void _later(HdrWindow? w) {
    w?._timer?.cancel();
    if (w == null || w._engine == null || w._closed) return;
    final wait = w._engine!.windowUse.value == VideoWindowUse.always
        ? Duration.zero
        : w.settle;
    w._timer = Timer(wait, () {
      final next = _busy?.then((_) => w._sync()) ?? w._sync();
      _busy = next;
      next.whenComplete(() {
        if (identical(_busy, next)) _busy = null;
      });
    });
  }

  Future<void> _sync() async {
    final engine = _engine;
    if (_closed || engine == null) return;
    try {
      final top = identical(_all.lastOrNull, this);
      final use = top ? engine.windowUse.value : VideoWindowUse.none;
      var on = use == VideoWindowUse.always;
      if (use == VideoWindowUse.hdr) {
        on = await _channel.invokeMethod<bool>('hdr') ?? false;
      }
      if (_closed || on == _open) return;
      if (!on) return await _leave();
      for (final w in [..._all]) {
        if (!identical(w, this)) await w._leave();
      }
      if (!_closed) await _show(engine);
    } on PlatformException catch (e) {
      debugPrint('pa_player: HDR window failed: $e');
    } on MissingPluginException {
      // No native side.
    }
  }

  Future<void> _leave() async {
    if (!_open) return;
    _open = false;
    await _engine?.showInTexture();
    await _close(_handle);
  }

  Future<void> _show(NativeVideoEngine engine) async {
    final handle = await _channel.invokeMethod<int>('open') ?? 0;
    if (handle == 0) return;
    if (_closed) return _close(handle);
    _handle = handle;
    _open = await engine.showInWindow(_Target(this, handle));
    if (!_open) await _close(handle);
  }

  Future<void> _close(int handle) async {
    try {
      await _channel.invokeMethod<void>('close', {'handle': handle});
    } on PlatformException catch (e) {
      debugPrint('pa_player: HDR window not closed: $e');
    } on MissingPluginException {
      // No native side.
    }
  }

  /// The player is closed. The engine leaves the window when it is disposed.
  Future<void> dispose() async {
    if (!enabled || _closed) return;
    _closed = true;
    _timer?.cancel();
    _engine?.windowUse.removeListener(_changed);
    _engine = null;
    WidgetsBinding.instance.removeObserver(this);
    _all.remove(this);
    _later(_all.lastOrNull);
    await _busy;
  }
}

class _Target implements NativeVideoTarget {
  _Target(this._owner, this.handle);
  final HdrWindow _owner;

  @override
  final int handle;

  @override
  void place(Rect rect) => unawaited(
    _owner._channel
        .invokeMethod<void>('place', {
          'x': rect.left.round(),
          'y': rect.top.round(),
          'width': rect.width.round(),
          'height': rect.height.round(),
        })
        .catchError((Object e) => debugPrint('pa_player: HDR window: $e')),
  );

  @override
  Future<void> close() async {
    _owner._open = false;
    await _owner._close(handle);
  }
}

/// A hole in the app's window: what lies under it shows through, and
/// [onPlaced] hears where the hole is, in pixels of the window.
class VideoHole extends LeafRenderObjectWidget {
  const VideoHole({required this.onPlaced, super.key}) : _hole = true;

  /// Only tells the place, without the hole.
  const VideoHole.placeOnly({required this.onPlaced, super.key})
    : _hole = false;
  final ValueChanged<Rect> onPlaced;
  final bool _hole;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderVideoHole(onPlaced, MediaQuery.devicePixelRatioOf(context), _hole);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderVideoHole)
        ..onPlaced = onPlaced
        ..hole = _hole
        ..pixelRatio = MediaQuery.devicePixelRatioOf(context);
}

class _RenderVideoHole extends RenderBox {
  _RenderVideoHole(this.onPlaced, this._pixelRatio, this._hole);
  ValueChanged<Rect> onPlaced;
  Rect? _placed;

  bool _hole;
  set hole(bool v) {
    if (v == _hole) return;
    _hole = v;
    markNeedsPaint();
  }

  double _pixelRatio;
  set pixelRatio(double v) {
    if (v == _pixelRatio) return;
    _pixelRatio = v;
    markNeedsPaint();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_hole) {
      context.canvas.drawRect(
        offset & size,
        Paint()..blendMode = BlendMode.clear,
      );
    }
    final rect = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & size,
    );
    final pixels = rect.topLeft * _pixelRatio & rect.size * _pixelRatio;
    if (pixels == _placed) return;
    _placed = pixels;
    onPlaced(pixels);
  }
}
