// SPDX-License-Identifier: MPL-2.0
//
// The idle screen of the TV mode (DSN-074, docs/design/tv-mode.md 10.14):
// after minutes without the remote a picture of a film that was not watched
// fills the screen, dimmed, with the time and the name, which change their
// place every minute. «OK» opens the film, any other key goes back to where
// the remote was. A TV box has a screen saver of its own; not here.
//
// The picture stands still: at rest the app draws one frame a minute.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent, PaMotion;
import 'package:pa_player/pa_player.dart' as player show Artwork;

import '../../integration/library.dart';
import '../../integration/player.dart' show MusicPlayerController, PlayRequest;
import '../../library/library_queries.dart';
import '../../platform/screen_held.dart';
import '../../screens/playback.dart' show nowPlayingOpen;
import '../../services/app_services.dart';
import '../../widgets/artwork.dart';
import '../parts/tv_parts.dart';
import '../quick_menu/quick_menu.dart' show TvTime;
import '../tv_input_signal.dart';
import '../tv_root.dart';

/// Films and shows for the idle screen, in a random order: not watched yet,
/// or favourites, with a wide picture. The queries are of the active profile,
/// so what is hidden from it or closed is not among them; «Personal» is no
/// part of the library's films at all.
Future<List<LibraryItem>> tvAmbientTitles(
  LibraryQueries queries,
  math.Random random, {
  int most = 40,
}) async {
  final found = <String, LibraryItem>{};
  for (final kind in const [ItemKind.movie, ItemKind.show]) {
    for (final filter in [
      if (queries.supportsFilters) ...const [
        LibraryFilter(watched: {WatchState.unwatched}),
        LibraryFilter(favorites: true),
      ] else
        const LibraryFilter(),
    ]) {
      final page = await queries.query(
        LibraryQuery(kind, filter: filter),
        limit: 400,
      );
      for (final i in page.items) {
        if ((i.backdropUrl ?? '').isNotEmpty) found[i.id] = i;
      }
    }
  }
  return (found.values.toList()..shuffle(random)).take(most).toList();
}

/// Opens the idle screen over the pages of a TV after a time without input.
class TvAmbientHost extends StatefulWidget {
  /// How soon after a program held the screen it is looked at again.
  static const askAgain = Duration(minutes: 1);

  const TvAmbientHost({
    super.key,
    required this.enabled,
    required this.busy,
    required this.open,
    required this.child,
  });

  /// The TV mode of a computer is on.
  final bool enabled;

  /// Something is watched or asked: a player, «Now playing», a form, the
  /// first start, the choice of a profile.
  final bool Function() busy;

  /// Opens the page of a title.
  final void Function(LibraryItem item) open;
  final Widget child;

  @override
  State<TvAmbientHost> createState() => _TvAmbientHostState();
}

class _TvAmbientHostState extends State<TvAmbientHost>
    with WidgetsBindingObserver {
  Timer? _timer;
  TvRootState? _root;
  late AppServices _services;
  bool _front = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    TvInputSignal.instance.addListener(_arm);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _services = Services.of(context);
    _arm();
  }

  @override
  void didUpdateWidget(TvAmbientHost old) {
    super.didUpdateWidget(old);
    if (widget.enabled != old.enabled) _arm();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _front = state == AppLifecycleState.resumed;
    _arm();
  }

  void _arm() {
    _timer?.cancel();
    _timer = null;
    final minutes = _services.tvMode.ambientMinutes;
    if (!widget.enabled || !_front || minutes == 0) return;
    _timer = Timer(Duration(minutes: minutes), () => unawaited(_show()));
  }

  Future<void> _show() async {
    if (!mounted || !widget.enabled || widget.busy()) return _arm();
    final started = _timer;
    final music = nowPlayingOpen && _services.music.playing
        ? _services.music
        : null;
    // Music of this app may hold the screen itself. A call that is over is
    // seen within a minute.
    if (music == null && screenHeld()) {
      _timer = Timer(TvAmbientHost.askAgain, () => unawaited(_show()));
      return;
    }
    List<LibraryItem> titles;
    try {
      titles = music != null
          ? const []
          : await tvAmbientTitles(
              LibraryQueries.forLibrary(_services.library),
              math.Random(),
            );
    } catch (e) {
      debugPrint('Idle screen: titles not read: $e');
      titles = const [];
    }
    // A key came meanwhile, or a film started.
    if (!mounted || !identical(started, _timer) || widget.busy()) return;
    final root = _root = TvRoot.maybeOf(context);
    root?.show(
      TvSlot.ambient,
      (_) => TvAmbient(
        titles: titles,
        music: music,
        now: _services.clock,
        close: _close,
        open: (item) {
          _close();
          widget.open(item);
        },
      ),
    );
  }

  void _close() {
    _root?.hide(TvSlot.ambient);
    _arm();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    TvInputSignal.instance.removeListener(_arm);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class TvAmbient extends StatefulWidget {
  const TvAmbient({
    super.key,
    required this.titles,
    required this.now,
    required this.close,
    required this.open,
    this.music,
  });

  /// What plays: its cover instead of a film, and «OK» only goes back to it.
  final MusicPlayerController? music;

  final List<LibraryItem> titles;
  final DateTime Function() now;
  final VoidCallback close;
  final ValueChanged<LibraryItem> open;

  /// How long a picture stays.
  static const each = Duration(minutes: 2);

  @override
  State<TvAmbient> createState() => _TvAmbientState();
}

class _TvAmbientState extends State<TvAmbient> {
  int _at = 0;
  Timer? _next;

  /// Keys of a gamepad and a phone come by the signal, not by the focus; the
  /// press that is still held when the screen comes is not for it.
  bool _closing = false;

  LibraryItem? get _item =>
      widget.titles.isEmpty ? null : widget.titles[_at % widget.titles.length];

  @override
  void initState() {
    super.initState();
    if (widget.titles.length > 1) {
      _next = Timer.periodic(TvAmbient.each, (_) => setState(() => _at++));
    }
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  void _leave([LibraryItem? open]) {
    if (_closing) return;
    _closing = true;
    open == null ? widget.close() : widget.open(open);
  }

  static final _ok = {
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
  };

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyDownEvent) {
      _leave(_ok.contains(e.logicalKey) ? _item : null);
    }
    // Nothing of it is for the page below.
    return KeyEventResult.handled;
  }

  /// Six places in turn, so nothing burns into the panel.
  static const _places = [
    Alignment(-1, 1),
    Alignment(1, -1),
    Alignment(-1, -1),
    Alignment(1, 1),
    Alignment(0, 1),
    Alignment(0, -1),
  ];

  @override
  Widget build(BuildContext context) {
    final music = widget.music;
    if (music == null) return _screen(context, null);
    return ListenableBuilder(
      listenable: music,
      builder: (context, _) => _screen(context, music.current),
    );
  }

  Widget _screen(BuildContext context, PlayRequest? track) {
    final item = _item;
    final motion = PaMotion.of(context);
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => _leave(),
        onPointerHover: (e) {
          // A mouse that was touched, not a page that moved under it.
          if (e.delta.distance > 2) _leave();
        },
        child: ColoredBox(
          key: const ValueKey('tv-ambient'),
          color: TvColours.room,
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedSwitcher(
                duration: motion.duration(const Duration(milliseconds: 1600)),
                child: track != null
                    ? _cover(track)
                    : item == null
                    ? const Center(child: PaCrescent(size: 200))
                    : ColorFiltered(
                        key: ValueKey(item.id),
                        // 35 % of the light of the picture.
                        colorFilter: ColorFilter.mode(
                          TvColours.room.withValues(alpha: .65),
                          BlendMode.srcATop,
                        ),
                        child: SizedBox.expand(
                          child: Artwork(
                            url: item.backdropUrl,
                            seed: item.id,
                            style: ArtStyle.backdrop,
                            wholeScreen: true,
                          ),
                        ),
                      ),
              ),
              TvTime(
                now: widget.now,
                builder: (context, now) => Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: tvPx(120),
                    vertical: tvPx(100),
                  ),
                  child: Align(
                    alignment: _places[now.minute % _places.length],
                    child: _words(
                      context,
                      now,
                      track?.title ?? item?.title,
                      track?.artist,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// An album plays for an hour: the cover moves with the clock.
  Widget _cover(PlayRequest track) => TvTime(
    key: ValueKey(track.uri),
    now: widget.now,
    builder: (context, now) => Align(
      alignment: Alignment(const [0.0, .5, -.5][now.minute % 3], 0),
      child: ColorFiltered(
        colorFilter: ColorFilter.mode(
          TvColours.room.withValues(alpha: .65),
          BlendMode.srcATop,
        ),
        child: SizedBox.square(
          key: const ValueKey('tv-ambient-cover'),
          dimension: tvPx(560),
          child: player.Artwork(request: track, radius: tvPx(32)),
        ),
      ),
    ),
  );

  Widget _words(
    BuildContext context,
    DateTime now,
    String? title,
    String? artist,
  ) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: tvPx(800)),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          TvTime.format(context, now),
          key: const ValueKey('tv-ambient-clock'),
          style: TextStyle(
            fontSize: tvPx(76),
            height: 1.1,
            fontWeight: FontWeight.w600,
            color: TvColours.text,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        if (title != null)
          Text(
            [title, ?artist].join(' · '),
            key: const ValueKey('tv-ambient-title'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: tvPx(29),
              height: 1.3,
              color: TvColours.text.withValues(alpha: .8),
            ),
          ),
      ],
    ),
  );
}
