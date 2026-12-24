// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'window_fullscreen.dart';

/// Picture-in-picture of the video player (PLAY-AND-008): Android
/// `enterPictureInPictureMode`, entered by a button or by itself when the
/// user leaves the app while a video plays (auto-enter on Android 12+,
/// `onUserLeaveHint` on 8–11).
///
/// The activity handles orientation and size changes itself
/// (`configChanges`), so the PiP window, the engine and its surface live
/// through a rotation.
///
/// On a computer (PLAY-DSK-005) it is the app's own window, made small and
/// kept above the others; the player draws its buttons, [drag] moves it and
/// [leave] makes it large again. [dimOthers] darkens the other monitors.
/// Where the window has no frame of the desktop's ([edges], Linux), its
/// edges are the app's: [resize] lets the desktop size it from one.
/// A Mac also tells when the window went in or out of full screen
/// ([noteWindowFullscreen]): there the system's own buttons do that too.
///
/// On an iPhone and iPad ([overApp], PLAY-APL-014) the system shows only the
/// film above everything, the app itself included, so the player keeps its
/// controls. Only an engine that draws with the system's layer can do it
/// ([SystemPipEngine]).
///
/// Elsewhere (and in tests, unless [enabled]) nothing happens and
/// [supported] is false.
class SystemPip {
  SystemPip({
    MethodChannel? channel,
    bool? enabled,
    bool? window,
    bool? edges,
    bool? leavesFullscreen,
    bool? overApp,
  }) : _channel = channel ?? const MethodChannel(channelName),
       overApp = overApp ?? (_iPhone && enabled != true),
       window = window ?? (_desktop && enabled != true),
       edges = edges ?? (_desktop && enabled != true && Platform.isLinux),
       leavesFullscreen =
           leavesFullscreen ??
           (_desktop && enabled != true && Platform.isMacOS),
       enabled =
           enabled ?? (!kIsWeb && (Platform.isAndroid || _desktop || _iPhone)) {
    if (this.enabled) _channel.setMethodCallHandler(_onCall);
  }

  static bool get _desktop =>
      !kIsWeb &&
      (Platform.isMacOS || Platform.isWindows || Platform.isLinux) &&
      // Nobody answers the channel on a test host.
      !Platform.environment.containsKey('FLUTTER_TEST');

  static bool get _iPhone => !kIsWeb && Platform.isIOS;

  static const channelName = 'app.kinolune/pip';

  /// The app-wide instance.
  static final SystemPip instance = SystemPip();

  final MethodChannel _channel;
  final bool enabled;

  /// It is a window of this app (a computer), not one of the system.
  final bool window;

  /// The window lies above the app, which stays as it is, and belongs to the
  /// engine (iOS).
  final bool overApp;

  /// The mini window is sized from edges the player draws: GTK hides the
  /// desktop's frame with the title bar (KDE, sway), and Wayland lets no
  /// app size its window by itself. Windows and macOS keep their own edges.
  final bool edges;

  /// [enter] takes the window out of full screen itself (macOS): the way out
  /// is an animation that only the native side sees the end of (BUG-237).
  final bool leavesFullscreen;

  /// How long [enter] waits for a computer's window. The native side gives
  /// up earlier by itself.
  static const enterTimeout = Duration(seconds: 8);

  /// «Затемнять другие мониторы»: while a film fills one, the others are
  /// dark. A computer's setting.
  final ValueNotifier<bool> dimOthers = ValueNotifier(false);
  bool _dimmed = false;

  /// The app is in a PiP window now: the player shows only the picture.
  final ValueNotifier<bool> active = ValueNotifier(false);

  /// The user closed the PiP window (not expanded it back), or a Mac's only
  /// window while the app stays for its remote (BUG-263): the video should
  /// pause.
  final ValueNotifier<int> dismissals = ValueNotifier(0);

  /// A Mac's only window is closed and the app stays (BUG-263). The app's
  /// lifecycle does not tell: the remote's capsule is a visible window.
  final ValueNotifier<bool> windowClosed = ValueNotifier(false);

  /// The last [enter] of a window that has no answer yet; null when none.
  Object? _entering;

  /// [leave] has no answer yet.
  bool _leaving = false;

  bool? _supported;
  String? _configured;

  /// The device has PiP and the user allows it for the app.
  Future<bool> supported() async {
    if (!enabled) return false;
    return _supported ??= await _call<bool>('isSupported') ?? false;
  }

  /// Lets the system enter PiP by itself when the user leaves the app
  /// ([autoEnter]: a video is playing); [width] / [height] give the
  /// window's shape.
  Future<void> configure({
    required bool autoEnter,
    int? width,
    int? height,
  }) async {
    if (!enabled || window) return;
    final key = '$autoEnter:$width:$height';
    if (key == _configured) return;
    _configured = key;
    await _call<void>('configure', {
      'autoEnter': autoEnter,
      'width': width,
      'height': height,
    });
  }

  /// Enters PiP now; false when the system refused or did not answer, or
  /// [leave] came first.
  Future<bool> enter({int? width, int? height}) async {
    if (!enabled) return false;
    final turn = Object();
    // Before the call: the window may move, and tell so, during it.
    if (window) _entering = turn;
    final answer = _call<bool>('enter', {'width': width, 'height': height});
    if (!window) return await answer ?? false;
    var late = false;
    final entered = await answer.timeout(
      enterTimeout,
      onTimeout: () {
        late = true;
        return false;
      },
    );
    if (_entering != turn) return false;
    _entering = null;
    // Nobody waits for it any more: the window must not shrink later.
    if (late) unawaited(_call<void>('leave'));
    if (entered != true) return false;
    active.value = true;
    return true;
  }

  /// A computer: the window is as it was. Also calls off an [enter] that
  /// still waits. [overApp]: the film is back in the app; [active] follows
  /// when the system says so.
  Future<void> leave() async {
    if (!enabled || !(window || overApp)) return;
    if (!active.value && _entering == null) return;
    if (overApp) return _call<void>('leave');
    _entering = null;
    _leaving = true;
    await _call<void>('leave');
    _leaving = false;
    active.value = false;
  }

  /// A computer: the window follows the mouse until the button is let go.
  Future<void> drag() async {
    if (enabled && window) await _call<void>('drag');
  }

  /// A computer: the desktop sizes the window from [edge] until the button
  /// is let go.
  Future<void> resize(MiniWindowEdge edge) async {
    if (enabled && window && edges) {
      await _call<void>('resize', {'edge': edge.index});
    }
  }

  /// A film fills the screen ([on]) or does not any more.
  Future<void> fullscreen(bool on) async {
    final dim = on && dimOthers.value;
    if (!enabled || !window || dim == _dimmed) return;
    _dimmed = dim;
    await _call<void>('dim', {'on': dim});
  }

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('pip: $method failed: ${e.message}');
      return null;
    }
  }

  Future<Object?> _onCall(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    if (call.method == 'fullscreen') {
      noteWindowFullscreen(
        args['on'] == true,
        own: args['asked'] == true || _entering != null || _leaving,
      );
    }
    if (call.method == 'closed') {
      windowClosed.value = true;
      dismissals.value++;
    }
    if (call.method == 'opened') windowClosed.value = false;
    if (call.method != 'changed') return null;
    onChanged(
      inPip: args['inPip'] == true,
      dismissed: args['dismissed'] == true,
    );
    return null;
  }

  /// The PiP mode changed (the native side, tests).
  @visibleForTesting
  void onChanged({required bool inPip, bool dismissed = false}) {
    active.value = inPip;
    if (dismissed) dismissals.value++;
  }
}

/// An engine whose film the system can show in its own window
/// ([SystemPip.overApp]).
abstract interface class SystemPipEngine {
  /// It can right now: the film on screen is one the system draws.
  ValueListenable<bool> get systemPip;
}

/// An edge or a corner of the mini window, in GDK's `GdkWindowEdge` order.
enum MiniWindowEdge {
  topLeft,
  top,
  topRight,
  left,
  right,
  bottomLeft,
  bottom,
  bottomRight,
}
