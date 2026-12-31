// SPDX-License-Identifier: MPL-2.0
//
// PLAY-018: the menu of a Blu-ray disc. The core runs the program of the
// disc and says which clip to play and which buttons to draw; the screen
// here plays the clip, draws the buttons over it and passes on the keys, the
// remote, the mouse and touches. What is chosen plays in the usual player,
// which has a button that comes back.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show paBackIcon;

import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart' show KButton;
import 'playback.dart' show discChapters, playVideo;
import 'video_opening.dart';

/// A menu that is not there after this long gives way to the film.
const discMenuPatience = Duration(seconds: 5);

/// What plays from the menu of a disc, for `playVideo`.
class DiscMenuChoice {
  DiscMenuChoice(this.disc, [this.step]);

  final DiscPlayback disc;

  /// Null: the film as it is, without a choice in the menu.
  final DiscMenuStep? step;

  /// The player closed at this position to show the menu.
  int? backToMenuAtMs;

  DiscTitle? get title => step?.title;

  /// Null: what the item plays anyway.
  String? get uri {
    final uris = title?.angleUris ?? const <String>[];
    if (uris.isEmpty) return null;
    return uris[step!.angle < uris.length ? step!.angle : 0];
  }

  /// Nothing but the film itself: any player will do.
  bool get plain =>
      step == null ||
      (step!.audio == null &&
          step!.subtitle == null &&
          step!.angle == 0 &&
          title?.id == disc.main?.id);
}

/// ISO 639-2 of [language] as discs write it (`deu`); empty: not known.
String discLanguage(String? language) {
  const terminology = {
    'ger': 'deu',
    'fre': 'fra',
    'chi': 'zho',
    'cze': 'ces',
    'dut': 'nld',
    'gre': 'ell',
    'rum': 'ron',
  };
  final code = normalizeLanguage(language) ?? '';
  return terminology[code] ?? code;
}

Future<DiscMenuSession?> _open(AppServices services, LibraryItem item) async {
  final library = services.library;
  if (library is! LibraryDiscMenu) return null;
  final ui = services.subtitleLanguages.firstOrNull;
  final policy = services.trackPolicy.value;
  final opening = (library as LibraryDiscMenu).discMenu(
    item,
    menu: discLanguage(ui),
    audio: discLanguage(policy.audioLanguages(interface: [?ui]).firstOrNull),
    subtitle: discLanguage(ui),
  );
  try {
    return await opening.timeout(discMenuPatience);
  } catch (e) {
    debugPrint('Menu of the disc ${item.id} not opened: $e');
    // Too slow: it may still open, for nobody.
    unawaited(opening.then((s) => s?.close(), onError: (Object _) {}));
    return null;
  }
}

/// Shows the menu of [disc] and plays what is chosen in it, until the viewer
/// leaves. A disc whose menu does not open plays its film. [fromFilmAtMs]:
/// the menu was asked for while the film played there.
Future<void> playDiscMenu(
  BuildContext context,
  LibraryItem item,
  DiscPlayback disc, {
  VideoOpening? opening,
  int? fromFilmAtMs,
  List<LibraryItem>? then,
}) async {
  final services = Services.read(context);
  opening?.waiting(context);
  final session = await _open(services, item);
  DiscMenuStep? step;
  try {
    step = await switch (fromFilmAtMs) {
      null => session?.start(),
      final at => session?.topMenu(at),
    }?.timeout(discMenuPatience);
  } catch (e) {
    debugPrint('Menu of the disc ${item.id} not started: $e');
  }
  try {
    if (!context.mounted || !(opening?.wanted ?? true)) return;
    opening?.end();
    var filmAtMs = fromFilmAtMs ?? 0;
    // Something was watched from the menu.
    var watched = false;
    while (true) {
      if (step != null &&
          step.what != DiscMenuDo.finished &&
          step.what != DiscMenuDo.title) {
        step = await Navigator.of(context, rootNavigator: true).push(
          MaterialPageRoute<DiscMenuStep>(
            fullscreenDialog: true,
            builder: (_) => DiscMenuScreen(
              session: session!,
              first: step!,
              engineFactory: services.filmEngineFactory,
            ),
          ),
        );
        // Back.
        if (step == null) return;
        watched = false;
      }
      if (!context.mounted) return;
      final title = step?.what == DiscMenuDo.title ? step : null;
      if (title == null && watched) return;
      watched = true;
      if (title == null || title.film) {
        final choice = DiscMenuChoice(disc, title);
        await playVideo(
          context,
          item,
          askVersion: false,
          fromStart: true,
          startPositionMs: title?.startMs ?? filmAtMs,
          then: then,
          chosen: choice,
        );
        final back = choice.backToMenuAtMs;
        // The film ended or was closed: back to its page.
        if (back == null || session == null || !context.mounted) return;
        filmAtMs = back;
        step = await session.topMenu(back);
        // No menu after all: the film goes on.
        if (step.what == DiscMenuDo.finished) watched = false;
      } else {
        final (position, ended) = await _playExtra(
          context,
          item,
          DiscMenuChoice(disc, title),
        );
        step = ended
            ? await session!.ended()
            : await session!.topMenu(position);
      }
      if (!context.mounted) return;
    }
  } catch (e) {
    debugPrint('Menu of the disc ${item.id}: $e');
  } finally {
    session?.close();
  }
}

/// Plays an extra chosen in the menu, without progress. Where it was left
/// and whether it played to its end.
Future<(int, bool)> _playExtra(
  BuildContext context,
  LibraryItem item,
  DiscMenuChoice choice,
) async {
  final services = Services.read(context);
  final title = choice.title!;
  final uri = choice.uri;
  var position = choice.step!.startMs;
  var ended = false;
  if (uri == null) return (position, true);
  final navigator = Navigator.of(context, rootNavigator: true);
  await navigator.push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PlayerScreen(
        filmHaptics: true,
        request: PlayRequest(
          uri: uri,
          title: item.title,
          startPositionMs: choice.step!.startMs,
          artworkUri: item.backdropUrl,
          artworkLater: () => item.posterUrl,
          durationMs: title.durationMs,
          chapters: title.chaptersMs.length < 2 ? null : discChapters(title),
          angles: title.angles.length > 1 ? title.angleUris : const [],
          streamLanguages: {
            for (final s in title.streams)
              if (s.language.isNotEmpty) s.id: s.language,
          },
          audioStream: choice.step!.audio,
          subtitleStream: choice.step!.subtitle,
        ),
        engineFactory: services.playerEngineFactory,
        onProgress: (at, _) => position = at,
        // Its end is the way back to the menu.
        onFinished: () {
          if (ended) return;
          ended = true;
          navigator.pop();
        },
        osdActions: (context) => [
          DiscMenuButton(onPressed: () => Navigator.of(context).pop()),
        ],
        subtitleSettings: services.subtitleSettings,
        subtitleLanguages: services.subtitleLanguages,
        seekStep: Duration(seconds: services.skipSeconds.value),
      ),
    ),
  );
  return (position, ended);
}

/// «В меню диска» in the player.
class DiscMenuButton extends StatelessWidget {
  const DiscMenuButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('osd-disc-menu'),
    color: KColors.onArt,
    tooltip: context.l10n.discMenuBack,
    icon: const Icon(Icons.album_outlined),
    onPressed: onPressed,
  );
}

/// The menu on the screen. Closes with what was chosen
/// ([DiscMenuDo.title]), with [DiscMenuDo.finished] when the film should
/// play instead of it, with nothing on Back.
class DiscMenuScreen extends StatefulWidget {
  const DiscMenuScreen({
    super.key,
    required this.session,
    required this.first,
    this.engineFactory,
  });

  final DiscMenuSession session;
  final DiscMenuStep first;
  final PlayerEngineFactory? engineFactory;

  @override
  State<DiscMenuScreen> createState() => _DiscMenuScreenState();
}

class _DiscMenuScreenState extends State<DiscMenuScreen>
    with WidgetsBindingObserver {
  /// How often the core is told the time: buttons move and light up by it.
  static const _beat = Duration(milliseconds: 40);

  /// The buttons of the app over the menu go away after this long.
  static const _chromeStays = Duration(seconds: 3);

  /// A clip that ends sooner did not play.
  static const _tooShort = Duration(milliseconds: 400);

  late final PlayerEngine _engine =
      (widget.engineFactory ?? MediaKitEngine.create)(video: true);
  final _clock = Stopwatch()..start();
  final _pictures = <int, ui.Image>{};
  final _overlay = ValueNotifier<_Drawn?>(null);
  final _focus = FocusNode();
  final _sinceClip = Stopwatch();
  late final Timer _timer;
  Timer? _hold;
  Timer? _chromeTimer;

  /// Calls to the core go one after another.
  Future<void> _queue = Future.value();
  bool _busy = false;
  DiscMenuStep? _clip;
  bool _opening = false;
  bool _clipEnded = false;
  int _shortClips = 0;
  bool _away = false;
  bool _background = false;
  bool _leaving = false;
  bool _chrome = true;
  bool _touched = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _engine.state.addListener(_onEngine);
    _timer = Timer.periodic(_beat, (_) => _tick());
    _showChrome();
    unawaited(_do(widget.first));
  }

  @override
  void dispose() {
    _leaving = true;
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _timer.cancel();
    _hold?.cancel();
    _chromeTimer?.cancel();
    _engine.state.removeListener(_onEngine);
    unawaited(_engine.dispose());
    _overlay.dispose();
    for (final i in _pictures.values) {
      i.dispose();
    }
    _pictures.clear();
    _focus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _background =
        state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    _follow();
  }

  /// The clip stands still while something is open over the menu (a film from
  /// the Finder) or the app is in the background.
  void _follow() {
    if (_leaving) return;
    final away = _background || !(ModalRoute.of(context)?.isCurrent ?? true);
    if (away == _away) return;
    _away = away;
    if (away) {
      _clock.stop();
      unawaited(_engine.pause());
    } else {
      _clock.start();
      if (!_clipEnded) unawaited(_engine.play());
    }
  }

  void _leave(DiscMenuStep? step) {
    if (_leaving || !mounted) return;
    _leaving = true;
    unawaited(_engine.pause());
    Navigator.of(context).pop(step);
  }

  void _film() => _leave(const DiscMenuStep(DiscMenuDo.finished));

  /// Asks the core and does what it says.
  Future<void> _ask(Future<DiscMenuStep> Function(DiscMenuSession s) call) {
    final next = _queue.then((_) async {
      if (_leaving) return;
      _busy = true;
      try {
        await _do(await call(widget.session));
      } catch (e) {
        debugPrint('Menu of a disc: $e');
        _film();
      } finally {
        _busy = false;
      }
    });
    return _queue = next;
  }

  Future<void> _do(DiscMenuStep step) async {
    if (_leaving) return;
    if (step.picture case final p?) unawaited(_draw(p));
    switch (step.what) {
      case DiscMenuDo.stay:
        break;
      case DiscMenuDo.seek:
        await _engine.seek(Duration(milliseconds: step.startMs));
      case DiscMenuDo.play:
        await _play(step);
      case DiscMenuDo.title || DiscMenuDo.finished:
        _leave(step);
    }
  }

  Future<void> _play(DiscMenuStep step) async {
    final uri = step.title?.angleUris.firstOrNull;
    if (uri == null) return _film();
    _hold?.cancel();
    final again = step.again && _clip != null;
    _clip = step;
    _opening = true;
    final start = Duration(milliseconds: step.startMs);
    if (again) {
      await _engine.seek(start);
      await _engine.play();
    } else {
      await _engine.open(
        [uri],
        start: start,
        play: !_away,
        autoLoadSubtitles: false,
      );
    }
    _opening = false;
    _clipEnded = false;
    _sinceClip
      ..reset()
      ..start();
    _onEngine();
  }

  void _onEngine() {
    if (_leaving || _opening) return;
    final s = _engine.state.value;
    if (s.error != null) return _film();
    if (!s.completed || _clipEnded || _clip == null) return;
    _clipEnded = true;
    _shortClips = _sinceClip.elapsed < _tooShort ? _shortClips + 1 : 0;
    if (_shortClips > 1) {
      // A clip of one frame that repeats is a still picture; without buttons
      // the disc goes round in circles.
      if (!_clip!.buttons) _film();
      return;
    }
    final hold = _clip!.holdSeconds;
    if (hold < 0) return;
    if (hold == 0) return unawaited(_ask((s) => s.ended()));
    _hold = Timer(
      Duration(seconds: hold),
      () => unawaited(_ask((s) => s.ended())),
    );
  }

  void _tick() {
    if (!mounted || _leaving) return;
    _follow();
    if (_away || _busy || _opening) return;
    final s = _engine.state.value;
    if (s.duration <= Duration.zero) return;
    unawaited(
      _ask(
        (m) => m.tick(
          clockMs: _clock.elapsedMilliseconds,
          positionMs: _engine.state.value.position.inMilliseconds,
        ),
      ),
    );
  }

  /// Past a clip without buttons (a logo, a warning).
  void _skip() {
    if (_clipEnded && _hold == null) return;
    _hold?.cancel();
    _hold = null;
    _clipEnded = true;
    unawaited(_ask((s) => s.ended()));
  }

  void _press(DiscMenuKey key) {
    if (_clip?.buttons ?? false) {
      unawaited(_ask((s) => s.press(key)));
    } else if (key == DiscMenuKey.enter) {
      _skip();
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final move = switch (key) {
      LogicalKeyboardKey.arrowUp => DiscMenuKey.up,
      LogicalKeyboardKey.arrowDown => DiscMenuKey.down,
      LogicalKeyboardKey.arrowLeft => DiscMenuKey.left,
      LogicalKeyboardKey.arrowRight => DiscMenuKey.right,
      _ => null,
    };
    if (move != null) {
      _press(move);
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA) {
      _press(DiscMenuKey.enter);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.gameButtonB) {
      _leave(null);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _showChrome() {
    _chromeTimer?.cancel();
    _chromeTimer = Timer(_chromeStays, () {
      if (mounted) setState(() => _chrome = false);
    });
    if (!_chrome) setState(() => _chrome = true);
  }

  void _point(Offset at, Size size, {required bool click}) {
    final menu = _overlay.value?.picture;
    if (click && !(_clip?.buttons ?? false)) return _skip();
    if (menu == null || menu.width == 0 || size.isEmpty) return;
    final x = (at.dx / size.width * menu.width).floor();
    final y = (at.dy / size.height * menu.height).floor();
    if (x < 0 || y < 0 || x >= menu.width || y >= menu.height) return;
    // Moves: only the last one counts.
    if (!click && _busy) return;
    unawaited(_ask((s) => s.point(x, y, click: click)));
  }

  /// Shows [picture] once all of its images are there.
  Future<void> _draw(DiscMenuPicture picture) async {
    final generation = ++_generation;
    for (final piece in picture.pieces) {
      if (_pictures.containsKey(piece.image)) continue;
      final pixels = await widget.session.image(piece.image);
      if (_leaving) return;
      if (pixels == null || _pictures.containsKey(piece.image)) continue;
      final image = await _decode(pixels, piece.width, piece.height);
      if (_leaving || _pictures.containsKey(piece.image)) {
        image?.dispose();
        continue;
      }
      if (image != null) _pictures[piece.image] = image;
    }
    if (_leaving || generation != _generation) return;
    _overlay.value = _Drawn(picture, Map.of(_pictures));
  }

  static Future<ui.Image?> _decode(Uint8List rgba, int width, int height) {
    if (width == 0 || height == 0 || rgba.length != width * height * 4) {
      return Future.value();
    }
    final p = Uint8List.fromList(rgba);
    for (var i = 0; i < p.length; i += 4) {
      final a = p[i + 3];
      if (a == 255) continue;
      p[i] = p[i] * a ~/ 255;
      p[i + 1] = p[i + 1] * a ~/ 255;
      p[i + 2] = p[i + 2] * a ~/ 255;
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      p,
      width,
      height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      key: const ValueKey('disc-menu'),
      backgroundColor: KColors.sunken,
      body: Semantics(
        label: l.discMenuTitle,
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Listener(
            onPointerHover: (_) => _showChrome(),
            onPointerDown: (e) {
              _touched = e.kind == ui.PointerDeviceKind.touch;
              _showChrome();
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: ValueListenableBuilder(
                    valueListenable: _overlay,
                    builder: (context, drawn, video) {
                      final p = drawn?.picture;
                      return AspectRatio(
                        aspectRatio: p == null || p.width == 0 || p.height == 0
                            ? 16 / 9
                            : _shape(p),
                        child: video,
                      );
                    },
                    child: LayoutBuilder(
                      builder: (context, box) => MouseRegion(
                        cursor: _chrome
                            ? SystemMouseCursors.basic
                            : SystemMouseCursors.none,
                        onHover: (e) =>
                            _point(e.localPosition, box.biggest, click: false),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (e) =>
                              _point(e.localPosition, box.biggest, click: true),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              _engine.buildVideo(context, fit: BoxFit.fill),
                              RepaintBoundary(
                                child: CustomPaint(
                                  key: const ValueKey('disc-menu-buttons'),
                                  painter: _MenuPainter(_overlay),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // For a finger and a mouse; the remote has Back.
                ExcludeFocus(
                  child: IgnorePointer(
                    ignoring: !_chrome,
                    child: AnimatedOpacity(
                      opacity: _chrome ? 1 : 0,
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      child: SafeArea(
                        child: Padding(
                          padding: EdgeInsets.all(_touched ? 16 : 24),
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                IconButton(
                                  key: const ValueKey('disc-menu-close'),
                                  color: KColors.onArt,
                                  tooltip: MaterialLocalizations.of(context)
                                      .backButtonTooltip,
                                  icon: Icon(paBackIcon),
                                  onPressed: () => _leave(null),
                                ),
                                KButton(
                                  key: const ValueKey('disc-menu-film'),
                                  icon: Icons.play_arrow_rounded,
                                  label: l.discMenuFilm,
                                  onPressed: _film,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A menu of a standard-definition clip has pixels that are not square:
  /// discs show it at 16:9 all the same.
  static double _shape(DiscMenuPicture p) =>
      p.height >= 720 ? p.width / p.height : 16 / 9;
}

/// The buttons with the images they need.
class _Drawn {
  const _Drawn(this.picture, this.images);

  final DiscMenuPicture picture;
  final Map<int, ui.Image> images;
}

class _MenuPainter extends CustomPainter {
  _MenuPainter(this.drawn) : super(repaint: drawn);

  final ValueNotifier<_Drawn?> drawn;

  @override
  void paint(Canvas canvas, Size size) {
    final d = drawn.value;
    if (d == null || d.picture.width == 0 || d.picture.height == 0) return;
    canvas
      ..clipRect(Offset.zero & size)
      ..scale(size.width / d.picture.width, size.height / d.picture.height);
    final paint = Paint()..filterQuality = FilterQuality.medium;
    for (final p in d.picture.pieces) {
      final image = d.images[p.image];
      if (image == null) continue;
      canvas.drawImage(image, Offset(p.x.toDouble(), p.y.toDouble()), paint);
    }
  }

  @override
  bool shouldRepaint(_MenuPainter old) => old.drawn != drawn;
}
