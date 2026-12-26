// SPDX-License-Identifier: MPL-2.0
//
// The trailer of a movie or show page (UI-036, ADR-0100): which one (the
// core picks it), when the banner plays it, and the full screen.
//
// The banner starts muted as soon as the page has opened, in a loop,
// when everything allows it:
//
// - autoplay is not «никогда», nor «только Wi-Fi» on mobile data (for
//   trailers that stream: online or from the server);
// - the system does not ask to reduce motion, Battery Saver is off;
// - the banner is on screen (not scrolled away), the page is not covered
//   by another route, the app is in the foreground, and on a TV the focus
//   is still in the top part of the page.
//
// Otherwise it pauses, and resumes when allowed again. Without a playable
// trailer the backdrop slowly moves instead («живой» фон), under the same
// conditions. Full screen plays with sound: own and server files in the
// app's player, online videos in the official embedded player. No request reaches YouTube before
// a page is opened; with internet trailers off none at all.

import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../achievements/foreign_player.dart';
import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../screens/video_opening.dart';
import '../services/app_services.dart';
import '../sources/jellyfin_link.dart' show JellyfinTrailers;
import 'trailer_platform.dart';
import 'trailer_settings.dart';
import '../theme/kinolune_theme.dart';

/// The player starts when the page has opened, not during its transition.
/// (An online trailer's frame is on the page from the start, UI-074.)
const trailerAutoplayDelay = Duration(milliseconds: 300);

/// What the top of the page shows.
enum TrailerBannerMode {
  /// The still backdrop.
  still,

  /// The backdrop slowly moving: no playable trailer.
  live,

  /// The trailer behind the scrims (own and server files).
  fullBleed,

  /// An online trailer in its own frame that nothing covers (YouTube and
  /// Vimeo policies).
  framed,
}

class TrailerController extends ChangeNotifier with WidgetsBindingObserver {
  TrailerController({
    required this.item,
    TrailerPlatform? platform,
    this.loop = true,
  }) : _platform = platform ?? TrailerPlatform.instance;

  final LibraryItem item;

  /// The banner of a title page plays in a loop; the banner over a list
  /// plays once and leaves the still picture (BUG-203).
  final bool loop;
  final TrailerPlatform _platform;

  Trailer? _trailer;
  List<String> _languages = const [];
  bool _loaded = false;
  bool _disposed = false;
  TrailerSettings _settings = const TrailerSettings();
  bool _powerSaving = false;
  bool _metered = false;
  AppServices? _services;
  PlayerEngineFactory? _engines;
  String _language = 'en';

  // Conditions of the banner.
  bool _delayDone = false;
  bool _visible = true;
  bool _covered = false;
  bool _foreground = true;
  bool _focusAway = false;
  bool _reduceMotion = false;
  bool _frameFits = true;
  Timer? _delay;

  TrailerSurface? _surface;
  bool _noSurface = false;
  bool _playing = false;
  bool _ended = false;
  bool _muted = true;

  /// The page's trailer; null while loading or when there is none.
  Trailer? get trailer => _trailer;
  bool get loaded => _loaded;
  TrailerSettings get settings => _settings;

  /// The banner's video, once it was started.
  TrailerSurface? get surface => _surface;

  /// A trailer that does not loop has played to its end.
  bool get ended => _ended;

  /// The banner is silent, as it always starts.
  bool get muted => _muted;

  /// DSN-019: the languages the trailer can be chosen in, the usual one
  /// first; empty when there is nothing to choose from.
  List<String> get languages => _languages.length > 1 ? _languages : const [];

  /// Plays the trailer in [language], one of [languages], now and whenever
  /// this title is opened; the usual one is no choice and is not kept.
  Future<void> chooseLanguage(String language) async {
    final services = _services;
    if (services == null || language == _trailer?.language) return;
    await TrailerSettings.writeLanguage(
      services.preferences,
      item.id,
      language == _languages.firstOrNull ? null : language,
    );
    final found = await findTrailer(
      services,
      item,
      language: _language,
      internet: _settings.internet,
    );
    // Nothing found (offline): what plays now stays.
    if (_disposed ||
        found == null ||
        found.videoKey == _trailer?.videoKey ||
        !trailerPlayableHere(found, _platform)) {
      return;
    }
    _muted = true;
    _ended = false;
    _replace(found);
  }

  Future<void> _readLanguages() async {
    final services = _services!;
    if (!(_trailer?.source.online ?? false)) return;
    if (services.library case final LibraryTrailers lib) {
      try {
        final found = await lib.trailerLanguages(
          item.id,
          uiLanguage: _language,
        );
        if (_disposed) return;
        _languages = found;
        notifyListeners();
      } catch (e) {
        debugPrint('Trailer languages of ${item.id} not read: $e');
      }
    }
  }

  /// Turns the sound of the banner on or off (the user's own press).
  void setMuted(bool muted) {
    final s = _surface;
    if (s == null || muted == _muted) return;
    _muted = muted;
    unawaited(s.setMuted(muted));
    notifyListeners();
  }

  /// The banner's video plays now (tests).
  bool get playing => _playing;

  /// Reads the settings and asks the core for the trailer; starts the
  /// autoplay delay. Call once from the page.
  Future<void> load(BuildContext context) async {
    final services = _services = Services.read(context);
    _engines = services.playerEngineFactory;
    _language = Localizations.localeOf(context).toLanguageTag();
    WidgetsBinding.instance.addObserver(this);
    SystemPip.instance.windowClosed.addListener(_update);
    _settings = await TrailerSettings.read(services.preferences);
    final found = await findTrailer(
      services,
      item,
      language: _language,
      internet: _settings.internet,
    );
    // «Только Wi-Fi»: a trailer that streams waits for Wi-Fi.
    if (found != null &&
        found.source != TrailerSource.file &&
        _settings.autoplay == TrailerAutoplay.wifiOnly) {
      _metered = await _platform.metered();
    }
    _powerSaving = await _platform.powerSaving();
    if (_disposed) return;
    // UI-054: only what plays inside the app is offered.
    _trailer = found != null && trailerPlayableHere(found, _platform)
        ? found
        : null;
    _loaded = true;
    _delay = Timer(trailerAutoplayDelay, () {
      _delayDone = true;
      _update();
    });
    _update();
    // Only the page of a title offers them, not the banner over a list.
    if (loop) await _readLanguages();
  }

  /// Autoplay is allowed by the settings, Battery Saver and the network.
  bool get autoplayAllowed {
    if (_settings.autoplay == TrailerAutoplay.never || _powerSaving) {
      return false;
    }
    final streams = _trailer?.source != TrailerSource.file;
    return !(_settings.autoplay == TrailerAutoplay.wifiOnly &&
        _metered &&
        streams);
  }

  bool get _conditions =>
      _loaded &&
      _delayDone &&
      autoplayAllowed &&
      !_reduceMotion &&
      _visible &&
      !_covered &&
      _foreground &&
      // BUG-263: a banner with sound must not play on without a window.
      !SystemPip.instance.windowClosed.value &&
      !_focusAway;

  /// What the top of the page shows now.
  TrailerBannerMode get mode {
    final t = _trailer;
    if (!_loaded || !autoplayAllowed || _reduceMotion) {
      return TrailerBannerMode.still;
    }
    // UI-074: the frame stands on the page at once, with the title's
    // picture until the video shows.
    final framed = (t?.source.online ?? false) && _frameFits;
    if (!_delayDone && !framed) return TrailerBannerMode.still;
    if (t == null || _noSurface || (_surface?.failed.value ?? false)) {
      return TrailerBannerMode.live;
    }
    if (t.source.online) {
      return _frameFits ? TrailerBannerMode.framed : TrailerBannerMode.live;
    }
    return TrailerBannerMode.fullBleed;
  }

  /// The backdrop moves (and not when the page is away or paused).
  bool get backdropMoves => mode == TrailerBannerMode.live && _conditions;

  /// The online trailer plays and shows its picture. Until then, and while
  /// it is paused, the frame has the title's picture: no black box with the
  /// site's buttons.
  bool get frameVisible => _surface?.showing.value ?? false;

  // ---- conditions reported by the page

  /// More than half of the banner is on screen.
  void setVisible(bool v) => _set(() => _visible = v, _visible != v);

  /// Another route covers the page (full screen, player, a dialog page).
  void setCovered(bool v) => _set(() => _covered = v, _covered != v);

  /// TV: the focus left the top part of the page.
  void setFocusAway(bool v) => _set(() => _focusAway = v, _focusAway != v);

  /// The system asks to reduce motion.
  void setReduceMotion(bool v) =>
      _set(() => _reduceMotion = v, _reduceMotion != v);

  /// An online trailer's frame fits above the title and buttons.
  void setFrameFits(bool v) => _set(() => _frameFits = v, _frameFits != v);

  void _set(VoidCallback change, bool changed) {
    if (!changed) return;
    change();
    _update();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = switch (state) {
      AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      _ => false,
    };
    if (fg && !_foreground) {
      // Battery Saver may have changed while away.
      unawaited(
        _platform.powerSaving().then((v) {
          if (_disposed || v == _powerSaving) return;
          _powerSaving = v;
          _update();
        }),
      );
    }
    _set(() => _foreground = fg, _foreground != fg);
  }

  void _update() {
    if (_disposed) return;
    final t = _trailer;
    final wanted =
        _conditions &&
        t != null &&
        !_noSurface &&
        !_ended &&
        (!t.source.online || _frameFits);
    if (wanted && _surface == null) {
      TrailerSurface? s;
      try {
        s = _platform.surface(
          t,
          muted: true,
          loop: loop,
          engines: _engines ?? MediaKitEngine.create,
          language: _language,
        );
      } catch (e) {
        // No player here (libmpv missing): the backdrop moves instead.
        debugPrint('Trailer surface not created: $e');
      }
      if (s == null) {
        _noSurface = true;
      } else {
        _surface = s;
        s.failed.addListener(_onFailed);
        s.ended.addListener(_onEnded);
        s.showing.addListener(notifyListeners);
      }
    }
    final s = _surface;
    if (s != null && wanted != _playing) {
      _playing = wanted;
      unawaited(wanted ? s.play() : s.pause());
    }
    notifyListeners();
  }

  void _onEnded() {
    if (loop || _ended || !(_surface?.ended.value ?? false)) return;
    _ended = true;
    _update();
  }

  void _onFailed() {
    final s = _surface;
    if (s == null || !s.failed.value) return;
    _playing = false;
    notifyListeners();
    if (s.refused) unawaited(_next());
  }

  /// UI-036: the site does not play this video here: the next one of the
  /// title, or none (then no button and the moving backdrop).
  Future<void> _next() async {
    final t = _trailer;
    if (t == null) return;
    final next = await nextTrailer(
      _services!,
      item,
      t,
      platform: _platform,
      language: _language,
    );
    if (!_disposed && identical(_trailer, t)) _replace(next);
  }

  void _replace(Trailer? next) {
    final old = _surface;
    _trailer = next;
    _surface = null;
    _noSurface = false;
    _playing = false;
    // The new one first: with one web view for the window it takes it over.
    _update();
    if (old != null) unawaited(_drop(old));
  }

  Future<void> _drop(TrailerSurface s) {
    s.failed.removeListener(_onFailed);
    s.ended.removeListener(_onEnded);
    s.showing.removeListener(notifyListeners);
    return s.dispose();
  }

  /// Plays the trailer full screen with sound; back or its end returns to
  /// the page where it was.
  Future<void> openFullScreen(BuildContext context) async {
    final t = _trailer;
    if (t == null) return;
    await openTrailerFullScreen(
      context,
      item,
      t,
      platform: _platform,
      language: _language,
      onReplaced: (next) {
        if (!_disposed) _replace(next);
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _delay?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    SystemPip.instance.windowClosed.removeListener(_update);
    final s = _surface;
    if (s != null) unawaited(_drop(s));
    super.dispose();
  }
}

/// The trailer of [item] as the page would find it: the media server's
/// one, else what the core picks ([LibraryTrailers]); null when there is
/// none or the library cannot look. [internet] off keeps TMDB, YouTube and
/// Vimeo out.
///
/// BUG-297: a restricted profile gets no internet trailers: their players
/// offer other videos and a way to the site, past every limit of the
/// profile. One that hides artwork gets none: a trailer is all stills.
Future<Trailer?> findTrailer(
  AppServices services,
  LibraryItem item, {
  required String language,
  required bool internet,
}) async {
  final profile = services.profileControl;
  if (profile.active?.hideArtwork ?? false) return null;
  final online = internet && !profile.restricted;
  String? server;
  if (services.jellyfin case final JellyfinTrailers j) {
    try {
      server = await j.serverTrailer(item.id);
    } catch (e) {
      debugPrint('Server trailer of ${item.id} not read: $e');
    }
  }
  if (services.library case final LibraryTrailers lib) {
    try {
      return await lib.trailer(
        item.id,
        uiLanguage: language,
        internet: online,
        serverUrl: server,
        language: await TrailerSettings.readLanguage(
          services.preferences,
          item.id,
        ),
      );
    } catch (e) {
      debugPrint('Trailer of ${item.id} not found: $e');
    }
  }
  return null;
}

/// UI-036: [refused] does not play embedded: tells the library and answers
/// with the next trailer that plays here; null when there is none.
Future<Trailer?> nextTrailer(
  AppServices services,
  LibraryItem item,
  Trailer refused, {
  required TrailerPlatform platform,
  required String language,
}) async {
  if (services.library case final LibraryTrailers lib) {
    try {
      await lib.refuseTrailer(refused);
    } catch (e) {
      debugPrint('Trailer of ${item.id} not refused: $e');
      return null;
    }
  }
  final next = await findTrailer(
    services,
    item,
    language: language,
    internet: (await TrailerSettings.read(services.preferences)).internet,
  );
  return next != null &&
          next.videoKey != refused.videoKey &&
          trailerPlayableHere(next, platform)
      ? next
      : null;
}

/// Plays [trailer] of [item] full screen with sound; back or its end
/// returns to where it was. Own and server files play in the app's player,
/// online videos in the official embedded player. [onReplaced]: the video
/// was refused by its site, this one (or none) is the title's now.
Future<void> openTrailerFullScreen(
  BuildContext context,
  LibraryItem item,
  Trailer trailer, {
  TrailerPlatform? platform,
  required String language,
  ValueChanged<Trailer?>? onReplaced,
}) async {
  final t = trailer;
  final p = platform ?? TrailerPlatform.instance;
  final services = Services.read(context);
  final uri = t.playbackUri;
  if (uri != null) {
    VideoOpening.drop(forVideo: true);
    services.music.pause();
    final player = GlobalKey<PlayerScreenState>();
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => PlayerScreen(
          key: player,
          // The end goes back to the page, like «Назад» (UI-036).
          onFinished: () => scheduleMicrotask(() {
            if (player.currentState case final p? when p.mounted) p.exit();
          }),
          request: PlayRequest(
            uri: uri,
            title: t.name.isEmpty
                ? item.title
                : '${item.title}  ${t.name}', // l10n-ignore
            artworkUri: item.backdropUrl,
            artworkLater: () => item.posterUrl,
            durationMs: t.extra?.durationMs,
          ),
          engineFactory: services.playerEngineFactory,
          onProgress: (_, _) {},
          subtitleSettings: services.subtitleSettings,
          subtitleLanguages: services.subtitleLanguages,
          seekStep: Duration(seconds: services.skipSeconds.value),
        ),
      ),
    );
    return;
  }
  // UI-054: never the browser or the site's app instead.
  if (!trailerPlayableHere(t, p)) return;
  VideoOpening.drop(forVideo: true);
  services.music.pause();
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => TrailerFullScreen(
        item: item,
        trailer: t,
        platform: p,
        language: language,
        next: (refused) async {
          final next = await nextTrailer(
            services,
            item,
            refused,
            platform: p,
            language: language,
          );
          onReplaced?.call(next);
          return next;
        },
      ),
    ),
  );
}

/// An online trailer full screen with sound, in the official embedded
/// player; nothing is drawn over the player. Back (the remote's, Esc, the
/// bar's arrow) and the end of the video return to the page.
class TrailerFullScreen extends StatefulWidget {
  const TrailerFullScreen({
    super.key,
    required this.item,
    required this.trailer,
    required this.platform,
    this.language = 'en',
    this.next,
  });

  final LibraryItem item;
  final Trailer trailer;

  /// Another trailer of the title when the site does not play this one.
  final Future<Trailer?> Function(Trailer refused)? next;
  final TrailerPlatform platform;
  final String language;

  @override
  State<TrailerFullScreen> createState() => _TrailerFullScreenState();
}

class _TrailerFullScreenState extends State<TrailerFullScreen> {
  late Trailer _trailer = widget.trailer;
  TrailerSurface? _surface;

  @override
  void initState() {
    super.initState();
    SystemPip.instance.dismissals.addListener(_pause);
    _open();
  }

  void _open() {
    TrailerSurface? s;
    try {
      s = widget.platform.surface(
        _trailer,
        muted: false,
        loop: false,
        engines: MediaKitEngine.create,
        language: widget.language,
      );
    } catch (e) {
      // BUG-129: no player here must not take the whole window down; the
      // page says so and its «Back» works.
      debugPrint('Trailer surface not created: $e');
    }
    _surface = s;
    s?.ended.addListener(_onEnded);
    s?.failed.addListener(_onFailed);
    // BUG-263: the next trailer does not start behind a closed window.
    if (!SystemPip.instance.windowClosed.value) unawaited(s?.play());
  }

  Future<void> _close(TrailerSurface? s) async {
    s?.ended.removeListener(_onEnded);
    s?.failed.removeListener(_onFailed);
    await s?.dispose();
  }

  /// Back to the page before the site's end screen with other videos.
  void _onEnded() {
    if (!(_surface?.ended.value ?? false) || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      unawaited(Navigator.maybePop(context));
    }
  }

  Future<void> _onFailed() async {
    final s = _surface;
    final next = widget.next;
    if (s == null || !s.failed.value || !s.refused || next == null) return;
    final t = await next(_trailer);
    if (!mounted || t == null || !identical(_surface, s)) return;
    setState(() {
      _trailer = t;
      // The new one first: with one web view for the window it takes it
      // over.
      _open();
    });
    unawaited(_close(s));
  }

  /// BUG-263: a Mac's window was closed, the app stays.
  void _pause() => unawaited(_surface?.pause());

  @override
  void dispose() {
    SystemPip.instance.dismissals.removeListener(_pause);
    unawaited(_close(_surface));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final s = _surface;
    // The page is above the shell, whose Esc it does not see (BUG-140).
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            unawaited(Navigator.maybePop(context)),
      },
      child: Focus(autofocus: true, child: _page(l, s)),
    );
  }

  Widget _page(AppLocalizations l, TrailerSurface? s) {
    return Scaffold(
      key: const ValueKey('trailer-full-screen'),
      backgroundColor: KColors.sunken,
      // The bar sits above the player, never over it.
      appBar: AppBar(
        backgroundColor: KColors.sunken,
        foregroundColor: KColors.onArt,
        toolbarHeight: 44,
        title: Text(
          l.detailTrailerTitle(widget.item.title),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        top: false,
        child: s == null
            ? Center(child: Text(l.detailTrailerUnavailable))
            : ValueListenableBuilder<bool>(
                valueListenable: s.failed,
                builder: (context, failed, _) => failed
                    ? Center(child: Text(l.detailTrailerUnavailable))
                    : ForeignPlayerScope(
                        active: _trailer.source.online,
                        child: s.build(context),
                      ),
              ),
      ),
    );
  }
}
