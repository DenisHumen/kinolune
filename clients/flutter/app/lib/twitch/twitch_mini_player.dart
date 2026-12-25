// SPDX-License-Identifier: MPL-2.0
//
// The mini player of a Twitch live stream (TWI-051), as in the Twitch app:
// «Свернуть» in the player's top bar (or a swipe down on a phone) and the
// broadcast goes on in a small window over the app while the user moves
// between sections. The window shows the picture, LIVE and the live viewer
// count (TWI-044), pause and close; a tap brings the player back with the
// same stream and chat. It sits in a corner and is dragged to the nearest
// one. Not on TV: there the OS's own picture-in-picture is used (TWI-014).
//
// Nothing is reopened: the player's widget keeps one [GlobalKey] and moves
// between the fullscreen route and the window in a single frame, so its
// state — the engine, the live proxy session, the chat feed, the latency
// controller — survives (Flutter reparents a keyed element instead of
// disposing it). The shell hosts the window over every section
// ([TwitchMiniPlayerHost]); the fullscreen route is pushed on the root
// navigator as before and popped when the player is minimized.
//
// Only the native player (full builds): the official embed (TWI-005) is a
// web view that cannot be moved like this, so it has no «Свернуть».

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';
import 'package:pa_player/pa_player.dart';

import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../screens/twitch/twitch_widgets.dart' show LiveViewerCount;
import '../screens/video_opening.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import 'twitch_service.dart';

/// The corner the mini window sits in.
enum TwitchMiniCorner {
  topLeft,
  topRight,
  bottomLeft,
  bottomRight;

  bool get left => this == topLeft || this == bottomLeft;
  bool get top => this == topLeft || this == topRight;
}

/// The corner nearest to [center] of the window in an [area].
TwitchMiniCorner nearestTwitchMiniCorner(Offset center, Size area) {
  final left = center.dx < area.width / 2;
  final top = center.dy < area.height / 2;
  return top
      ? (left ? TwitchMiniCorner.topLeft : TwitchMiniCorner.topRight)
      : (left ? TwitchMiniCorner.bottomLeft : TwitchMiniCorner.bottomRight);
}

/// Width of the mini window in an [area] (16:9): half of a phone's width
/// (160–240), 320 on larger windows.
double twitchMiniWidth(Size area) =>
    area.width < 600 ? (area.width * 0.5).clamp(160.0, 240.0) : 320.0;

/// Gap between the window and the edges of its area.
const kTwitchMiniMargin = 12.0;

/// What the mini player needs from the player it hosts.
abstract interface class TwitchMiniPlayable {
  /// The engine that plays now; null while the stream is being resolved.
  PlayerEngine? get engine;

  /// The player went into the window ([mini]) or back to its route.
  void miniChanged(bool mini);
}

/// One live stream that can go into the mini window and back.
class TwitchMiniSession {
  TwitchMiniSession._(this.target, this.playerKey, this.stateKey, this.player);

  final TwitchPlayTarget target;

  /// The key the player keeps in the route and in the window.
  final GlobalKey playerKey;

  /// The key of the [TwitchMiniPlayable] inside [player].
  final GlobalKey stateKey;

  /// The player's widget, keyed by [playerKey].
  final Widget player;

  final Completer<void> _done = Completer<void>();

  /// Completes when the stream is closed (not when it is minimized).
  Future<void> get done => _done.future;

  TwitchMiniPlayable? get _playable {
    final s = stateKey.currentState;
    return s is TwitchMiniPlayable ? s as TwitchMiniPlayable : null;
  }

  /// The engine of the player; null before it has one.
  PlayerEngine? get engine => _playable?.engine;
}

/// Builds the player of a session: [key] goes on its root widget,
/// [stateKey] on the [TwitchMiniPlayable] inside, [onMinimize] is its
/// «Свернуть».
typedef TwitchMiniPlayerBuilder = Widget Function(
  GlobalKey key,
  GlobalKey stateKey,
  VoidCallback onMinimize,
);

/// The live stream that can be minimized: its fullscreen route, the mini
/// window and the corner of it. One per shell.
class TwitchMiniPlayerController extends ChangeNotifier {
  TwitchMiniSession? _session;
  var _minimized = false;
  ModalRoute<void>? _route;
  NavigatorState? _navigator;
  var _disposed = false;
  TwitchMiniCorner _corner = TwitchMiniCorner.bottomRight;

  /// The stream in the player or in the window; null: none.
  TwitchMiniSession? get session => _session;

  /// The one whose stream is in the mini window now.
  static TwitchMiniPlayerController? _withWindow;

  /// Closes the mini window, if there is one: a film starts from outside
  /// the app (BUG-272).
  static void closeWindow() => _withWindow?.close();

  /// The stream plays in the mini window.
  bool get minimized => _session != null && _minimized;

  /// Where the window sits.
  TwitchMiniCorner get corner => _corner;
  set corner(TwitchMiniCorner c) {
    if (c == _corner) return;
    _corner = c;
    _notify();
  }

  /// The controller of the shell around [context]; null outside a shell
  /// (and on TV, where the shell has none).
  static TwitchMiniPlayerController? maybeOf(BuildContext context) => context
      .getInheritedWidgetOfExactType<_TwitchMiniPlayerScope>()
      ?.controller;

  /// Opens [target] in the fullscreen player on the root navigator of
  /// [context]. The channel already in the window comes back up instead
  /// of opening twice; another stream there is closed first. Completes
  /// when the stream is closed.
  Future<void> open(
    BuildContext context,
    TwitchPlayTarget target,
    TwitchMiniPlayerBuilder build,
  ) {
    final current = _session;
    if (current != null) {
      if (_minimized && current.target.login == target.login) {
        restore();
        return current.done;
      }
      close();
    }
    final key = GlobalKey(debugLabel: 'twitch-mini-player');
    final stateKey = GlobalKey(debugLabel: 'twitch-mini-playable');
    final session = TwitchMiniSession._(
      target,
      key,
      stateKey,
      build(key, stateKey, minimize),
    );
    _session = session;
    _minimized = false;
    _navigator = Navigator.of(context, rootNavigator: true);
    _push(session);
    _notify();
    return session.done;
  }

  void _push(TwitchMiniSession session) {
    final nav = _navigator;
    if (nav == null || !nav.mounted) {
      _end(session);
      return;
    }
    // The stream comes back over the whole window.
    VideoOpening.drop(forVideo: true);
    final route = MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => _TwitchPlayerSlot(controller: this, session: session),
    );
    _route = route;
    unawaited(nav.push(route));
    // Back (or the player's own exit) closes the stream; a pop because
    // the player went into the window does not.
    unawaited(
      route.popped.then((_) {
        if (identical(_route, route) && !_minimized) _end(session);
      }),
    );
  }

  /// The player goes into the window; its route is popped.
  void minimize() {
    final s = _session;
    if (s == null || _minimized) return;
    _minimized = true;
    _withWindow = this;
    final route = _route;
    // The window takes the player in this frame, the route lets it go.
    _notify();
    s._playable?.miniChanged(true);
    _systemBars(immersive: false);
    if (route != null && route.isActive) {
      final nav = route.navigator;
      if (route.isCurrent) {
        nav?.pop();
      } else {
        nav?.removeRoute(route);
      }
    }
  }

  /// The player comes back to its fullscreen route from the window.
  void restore() {
    final s = _session;
    if (s == null || !_minimized) return;
    _minimized = false;
    _windowGone();
    // The route takes the player in the frame the window lets it go.
    _notify();
    _push(s);
    s._playable?.miniChanged(false);
    _systemBars(immersive: true);
  }

  /// Stops the stream: the player (and with it the engine, the proxy and
  /// the chat) is disposed.
  void close() {
    final s = _session;
    if (s == null) return;
    final route = _minimized ? null : _route;
    _end(s);
    if (route != null && route.isActive) {
      final nav = route.navigator;
      if (route.isCurrent) {
        nav?.pop();
      } else {
        nav?.removeRoute(route);
      }
    }
  }

  void _end(TwitchMiniSession session) {
    if (!identical(_session, session)) return;
    final wasMini = _minimized;
    _session = null;
    _minimized = false;
    _windowGone();
    _route = null;
    if (!session._done.isCompleted) session._done.complete();
    _notify();
    if (wasMini) _systemBars(immersive: false);
  }

  void _windowGone() {
    if (identical(_withWindow, this)) _withWindow = null;
  }

  /// Play or pause the stream in the window.
  Future<void> togglePause() async {
    final e = _session?.engine;
    if (e == null) return;
    e.state.value.playing ? await e.pause() : await e.play();
  }

  static void _systemBars({required bool immersive}) {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ),
    );
  }

  /// The route builds the player (not the window).
  bool _routeShows(TwitchMiniSession session, Route<dynamic>? route) {
    // Closed or replaced: the route keeps it until it is gone.
    if (!identical(_session, session)) return true;
    return !_minimized && identical(route, _route);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    final s = _session;
    if (s != null && !s._done.isCompleted) s._done.complete();
    _session = null;
    _windowGone();
    _disposed = true;
    super.dispose();
  }
}

class _TwitchMiniPlayerScope extends InheritedWidget {
  const _TwitchMiniPlayerScope({
    required this.controller,
    required super.child,
  });

  final TwitchMiniPlayerController controller;

  @override
  bool updateShouldNotify(_TwitchMiniPlayerScope old) =>
      !identical(controller, old.controller);
}

/// The player in the window: no controls, no chat, no keys.
class TwitchMiniMode extends InheritedWidget {
  const TwitchMiniMode({super.key, required super.child});

  /// Whether [context] is the player inside the mini window.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TwitchMiniMode>() != null;

  @override
  bool updateShouldNotify(TwitchMiniMode old) => false;
}

/// The page of the fullscreen route: the player, unless it is in the
/// window.
class _TwitchPlayerSlot extends StatelessWidget {
  const _TwitchPlayerSlot({required this.controller, required this.session});

  final TwitchMiniPlayerController controller;
  final TwitchMiniSession session;

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => controller._routeShows(session, route)
          ? session.player
          : ColoredBox(
              key: const ValueKey('twitch-mini-slot-empty'),
              color: KColors.sunken,
            ),
    );
  }
}

/// The shell's layer for the mini window over [child] (every section).
/// [padding]: what the window keeps clear of (tabs, the sidebar, the music
/// bar). No window on TV.
class TwitchMiniPlayerHost extends StatelessWidget {
  const TwitchMiniPlayerHost({
    super.key,
    required this.controller,
    required this.child,
    this.padding = EdgeInsets.zero,
  });

  final TwitchMiniPlayerController controller;
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    if (FormFactorScope.of(context) == FormFactor.tv) return child;
    return _TwitchMiniPlayerScope(
      controller: controller,
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final s = controller.session;
              if (s == null || !controller.minimized) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: padding + MediaQuery.paddingOf(context),
                child: _MiniWindow(controller: controller, session: s),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _MiniWindow extends StatefulWidget {
  const _MiniWindow({required this.controller, required this.session});

  final TwitchMiniPlayerController controller;
  final TwitchMiniSession session;

  @override
  State<_MiniWindow> createState() => _MiniWindowState();
}

class _MiniWindowState extends State<_MiniWindow> {
  /// Top-left of the window while it is dragged; null: in its corner.
  Offset? _drag;

  Offset _cornerOffset(TwitchMiniCorner c, Size area, Size window) => Offset(
    c.left ? kTwitchMiniMargin : area.width - window.width - kTwitchMiniMargin,
    c.top ? kTwitchMiniMargin : area.height - window.height - kTwitchMiniMargin,
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, c) {
        final area = c.biggest;
        final width = twitchMiniWidth(area);
        final window = Size(width, width * 9 / 16);
        final at =
            _drag ?? _cornerOffset(widget.controller.corner, area, window);
        final login = widget.session.target.login ?? '';
        return Stack(
          children: [
            AnimatedPositioned(
              key: const ValueKey('twitch-mini-player'),
              duration: _drag != null || reduceMotion
                  ? Duration.zero
                  : KMotion.page,
              curve: Curves.easeOutCubic,
              left: at.dx,
              top: at.dy,
              width: window.width,
              height: window.height,
              child: Semantics(
                container: true,
                button: true,
                label: l.twitchMiniLabel(login),
                hint: l.twitchMiniExpand,
                onTap: widget.controller.restore,
                child: GestureDetector(
                  key: const ValueKey('twitch-mini-window'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.controller.restore,
                  onPanStart: (_) => setState(() => _drag = at),
                  onPanUpdate: (d) => setState(() {
                    final p = (_drag ?? at) + d.delta;
                    _drag = Offset(
                      p.dx.clamp(0, area.width - window.width),
                      p.dy.clamp(0, area.height - window.height),
                    );
                  }),
                  onPanEnd: (_) => _snap(area, window),
                  onPanCancel: () => _snap(area, window),
                  child: _MiniFrame(
                    controller: widget.controller,
                    session: widget.session,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  void _snap(Size area, Size window) {
    final at = _drag;
    if (at == null) return;
    final center = at + Offset(window.width / 2, window.height / 2);
    widget.controller.corner = nearestTwitchMiniCorner(center, area);
    setState(() => _drag = null);
  }
}

/// The picture with LIVE, the viewer count, pause and close over it.
class _MiniFrame extends StatelessWidget {
  const _MiniFrame({required this.controller, required this.session});

  final TwitchMiniPlayerController controller;
  final TwitchMiniSession session;

  /// The player lays out at this size and is scaled into the window: its
  /// layout does not have to fit 160 px.
  static const _playerSize = Size(1280, 720);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final login = session.target.login;
    final services = Services.read(context);
    final channel = login == null || login.isEmpty
        ? null
        : services.twitch.channelOf(login);
    final radius = BorderRadius.circular(12);
    final media = MediaQuery.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: KColors.sunken.withValues(alpha: .6),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: ColoredBox(
          color: KColors.sunken,
          child: Stack(
            fit: StackFit.expand,
            children: [
              IgnorePointer(
                child: ExcludeFocus(
                  child: ExcludeSemantics(
                    child: FittedBox(
                      fit: BoxFit.cover,
                      clipBehavior: Clip.hardEdge,
                      child: SizedBox.fromSize(
                        size: _playerSize,
                        child: MediaQuery(
                          data: media.copyWith(
                            size: _playerSize,
                            padding: EdgeInsets.zero,
                            viewPadding: EdgeInsets.zero,
                            viewInsets: EdgeInsets.zero,
                          ),
                          child: TwitchMiniMode(child: session.player),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              // A scrim under the badges.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 40,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          KColors.sunken.withValues(alpha: .75),
                          KColors.sunken.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 8,
                bottom: 6,
                right: 8,
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: KColors.live,
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Text(
                        l.twitchPlayerLive,
                        style: const TextStyle(
                          color: KColors.onArt,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: .2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (login != null && login.isNotEmpty)
                      Flexible(
                        child: LiveViewerCount(
                          key: const ValueKey('twitch-mini-viewers'),
                          login: login,
                          userId: channel?.userId,
                          stream: channel == null
                              ? null
                              : services.twitch.liveOf(channel),
                          compact: true,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                          color: KColors.onArt,
                        ),
                      ),
                  ],
                ),
              ),
              Positioned(
                top: 4,
                right: 4,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _PauseButton(controller: controller, session: session),
                    const SizedBox(width: 4),
                    _GlassButton(
                      key: const ValueKey('twitch-mini-close'),
                      icon: Icons.close_rounded,
                      tooltip: l.twitchMiniClose,
                      onPressed: controller.close,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PauseButton extends StatefulWidget {
  const _PauseButton({required this.controller, required this.session});

  final TwitchMiniPlayerController controller;
  final TwitchMiniSession session;

  @override
  State<_PauseButton> createState() => _PauseButtonState();
}

class _PauseButtonState extends State<_PauseButton> {
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final engine = widget.session.engine;
    Widget button(bool playing) => _GlassButton(
      key: const ValueKey('twitch-mini-pause'),
      icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
      tooltip: playing ? l.twitchMiniPause : l.commonPlay,
      onPressed: () async {
        await widget.controller.togglePause();
        if (mounted) setState(() {});
      },
    );
    if (engine == null) return button(true);
    return ValueListenableBuilder<EngineState>(
      valueListenable: engine.state,
      builder: (context, s, _) => button(s.playing),
    );
  }
}

/// A round liquid-glass button over the video (DSN-024 material).
class _GlassButton extends StatelessWidget {
  const _GlassButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        onTap: onPressed,
        child: PaGlass(
          level: PaGlassLevel.thin,
          borderRadius: BorderRadius.circular(16),
          child: InkResponse(
            onTap: onPressed,
            radius: 18,
            child: SizedBox.square(
              dimension: 32,
              child: Icon(icon, size: 18, color: KColors.onArt),
            ),
          ),
        ),
      ),
    );
  }
}
