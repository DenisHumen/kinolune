// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerDownEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaDrop,
        PaFoldPane,
        PaFoldSide,
        PaGlassDrops,
        PaGlassSettings,
        PaMoonRing,
        PaMotion,
        PaPerformanceProfile;
import 'package:pa_haptics/pa_haptics.dart';

import '../engine/audio_processing.dart';
import '../engine/media_kit_engine.dart';
import '../engine/playback_error.dart';
import '../engine/playback_stats.dart';
import '../engine/player_engine.dart';
import '../engine/quality_governor.dart';
import '../engine/source_check.dart';
import '../l10n/pa_player_strings.dart';
import '../play_request.dart';
import '../subtitles/subtitle_overlay.dart';
import '../subtitles/subtitle_policy.dart';
import '../subtitles/subtitle_rendering.dart';
import '../subtitles/subtitle_style.dart';
import '../system/hdr_window.dart';
import '../system/loudness.dart';
import '../system/media_session.dart';
import '../system/phone_turn.dart';
import '../system/pip.dart';
import '../system/window_fullscreen.dart';
import '../tracks/track_policy.dart';
import '../ui/back_icon.dart';
import '../ui/focus_button.dart';
import '../ui/focus_look.dart';
import '../ui/player_glyphs.dart';
import '../ui/scrubber.dart';
import '../ui/tokens.dart';
import 'osd_controller.dart';
import 'osd_model.dart';
import 'osd_overlays.dart';
import 'osd_panels.dart';
import 'player_bar.dart';
import 'player_bar_strings.dart';
import 'player_light.dart';
import 'player_prompts.dart';
import 'player_unavailable.dart';
import 'progress_reporter.dart';
import 'screen_brightness.dart';
import 'sleep_timer.dart';
import 'sleep_timer_strings.dart';
import 'sleep_timer_widgets.dart';
import 'tv/tv_captions.dart';
import 'tv/tv_next.dart';
import 'tv/tv_panel.dart';
import 'tv/tv_thread.dart';
import 'tv/tv_waiting.dart';
import 'up_next.dart';

part 'mini_window.dart';

/// Fullscreen video player with a tvOS-style OSD.
///
/// Texts come from [PaPlayerStrings.of] (English and Russian).
///
/// Controls: mouse/touch; keyboard (Space play/pause, ←/→ ±[seekStep],
/// ↑/↓ show OSD and move focus (with [arrowChapters] and the OSD hidden:
/// previous/next chapter), PageUp/PageDown or media prev/next chapter,
/// J / K / L back, pause, forward, P the mini window of a computer,
/// [ / ] slower/faster, Z zoom, S statistics, C chapters, F fullscreen,
/// I info, M mute, Esc back); Android TV remote (Select play/pause or
/// activate, Skip Intro while the OSD is hidden; ←/→ seek; Back closes
/// panel / exits).
///
/// OSD (UI-013, design 01 §2.2–2.3): scrubber with trickplay previews and
/// chapter markers, "remaining" and "ends at", track, speed and zoom
/// panels, Skip Intro / Credits ([PlayRequest.skipSegments]), the Up Next
/// card (also during the credits), a live stats overlay; on touch screens
/// double-tap the sides to seek, swipe up/down on the left half for
/// brightness and on the right half for volume, pinch to zoom, and hold
/// for 2× speed. It hides after [PaTokens.osdAutoHide] of inactivity while
/// playing.
///
/// Playback session (PLAY-005): progress is reported every
/// [progressInterval] while playing, on pause, seek, exit and when the app
/// goes to the background. With [loadNext] the end of the video shows an
/// Up Next card that counts [upNextCountdown] down and plays the next item
/// in the same player ([continuousPlayback]); Enter plays it now, Esc
/// cancels.
///
/// Subtitles (PLAY-007): the sidecars of [PlayRequest.subtitles] are loaded
/// on open and a track is picked by [pickSubtitle] (the series' remembered
/// choice, else the user's [subtitleLanguages] and forced tracks); the
/// overlay draws them in the [subtitleSettings] style, by default the
/// system caption style. A choice or delay made in the subtitles panel is
/// reported to [onSubtitleMemory] for the request's series and carries over
/// to the next episode.
///
/// Tracks and sound (PLAY-004): when a file opens, the audio track is
/// picked by [pickAudio] from the profile's [trackPolicy] (Auto, the
/// title's [PlayRequest.originalLanguage], or the user's languages) and
/// the subtitle track by [pickSubtitle] for that audio; a choice the user
/// made for the series wins over both. The audio track and the audio
/// delay chosen in the audio panel are remembered for the series with the
/// subtitle choice ([TrackMemory]). [audioProcessing] (stereo downmix,
/// LFE, Volume Boost with a limiter) is applied to the engine; the audio
/// panel's quick toggles report changes to [onAudioProcessing].
///
/// Track panels (UI-014, ADR-0114): audio, subtitles and video are tabs of
/// one panel, beside the picture, as a bottom sheet on a phone-sized
/// screen, or across the top with [tvLayout]. The subtitles tab has a
/// quick style (size, height, background) reported to
/// [onSubtitleSettings]; the video tab switches video streams of a
/// [VideoTrackEngine] (not remembered).
///
/// System integration (PLAY-AND-008): the player claims the
/// [mediaSession] (notification, lock screen, headset buttons, audio
/// focus) while it is open, and on Android enters picture-in-picture
/// ([pip]) from the OSD button or by itself when the user leaves the app
/// during playback; in the PiP window only the picture and subtitles are
/// drawn, and closing the window pauses the video. Without a PiP window
/// (PiP off or unsupported, Android TV) the video pauses when the app goes
/// to the background ([pauseInBackground], ADR-0181): only music plays on
/// without the UI.
///
/// Sleep timer (PLAY-022): the OSD's moon button opens the [sleepTimer]
/// choices («в конце серии» only with [sleepEndOfItem] and not live); in
/// the last 30 s the volume fades and «Пауза через 30 с — Продлить» shows,
/// then the video pauses, saves its progress and Up Next does not start.
/// After a few automatic Up Next episodes in a row without a key, click or
/// tap it asks «Вы ещё смотрите?» and pauses without an answer.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.request,
    required this.onProgress,
    this.onFinished,
    this.engineFactory,
    this.progressInterval = const Duration(seconds: 1),
    this.seekStep = const Duration(seconds: 10),
    this.loadNext,
    this.continuousPlayback = true,
    this.upNextCountdown = const Duration(seconds: 10),
    this.skipMode = SkipMode.button,
    this.autoSkipDelay = const Duration(seconds: 3),
    this.skipSegmentsRefresh = const Duration(seconds: 15),
    this.subtitleSettings,
    this.subtitleLanguages = const [],
    this.captionStyleLoader,
    this.onSubtitleMemory,
    this.pickSubtitleFile,
    this.trackPolicy,
    this.audioProcessing,
    this.onAudioProcessing,
    this.screenBrightness,
    this.clock,
    this.speeds = kPlaybackSpeeds,
    this.osdActions,
    this.liveBar,
    this.canSeek,
    this.onLiveSeek,
    this.onGoLive,
    this.liveSkips,
    this.mediaSession,
    this.loudness,
    this.captionsAfterSkip = false,
    this.onQuickMenu,
    this.pip,
    this.pauseInBackground,
    this.tvLayout = false,
    this.tvActions,
    this.tvChanges,
    this.gamepad,
    this.gamepadOkRight = false,
    this.onSubtitleSettings,
    this.arrowChapters = false,
    this.onArrowDown,
    this.timelineHeader,
    this.sleepTimer,
    this.sleepEndOfItem = true,
    this.filmHaptics = false,
  });

  final PlayRequest request;

  /// Saves the stats of the playing item into a diagnostic report and
  /// shows where it went (PLAY-010, CORE-008); set once by the app. Null:
  /// the info panel has no «Сохранить отчёт» row.
  static StatsReportExporter? statsExporter;

  /// Called every [progressInterval] while playing, and on pause, seek, exit.
  final void Function(int positionMs, int durationMs) onProgress;

  /// Called once when playback reaches the end.
  final VoidCallback? onFinished;

  /// Engine override (tests). Defaults to [MediaKitEngine].
  final PlayerEngineFactory? engineFactory;
  final Duration progressInterval;
  final Duration seekStep;

  /// Loads what plays after [request] (Up Next); null result: nothing.
  final Future<UpNextItem?> Function()? loadNext;

  /// Play the next item by itself after the countdown; off: the Up Next
  /// card waits for "Play now".
  final bool continuousPlayback;
  final Duration upNextCountdown;

  /// What happens in an intro, recap or credits segment
  /// ([PlayRequest.skipSegments]): a button, an automatic skip after
  /// [autoSkipDelay] of playback or at once, or nothing. Skipping credits
  /// that run to the end plays the Up Next item.
  final SkipMode skipMode;
  final Duration autoSkipDelay;

  /// How often the player asks [PlayRequest.refreshSkipSegments] for
  /// segments found while the item plays (BUG-084).
  final Duration skipSegmentsRefresh;

  /// Subtitle style settings; null: the defaults (system style).
  final ValueListenable<SubtitleSettings>? subtitleSettings;

  /// Languages the user reads and listens to, best first (ISO 639 codes,
  /// e.g. the UI language): the "Auto" languages of [trackPolicy]. For
  /// subtitles the system caption language comes first if set.
  final List<String> subtitleLanguages;

  /// What the player picks by itself (PLAY-004); null: [TrackPolicy] with
  /// Auto everywhere (the PLAY-007 behaviour).
  final TrackPolicy? trackPolicy;

  /// Sound processing of the profile (PLAY-004); null: none.
  final ValueListenable<AudioProcessing>? audioProcessing;

  /// The audio panel changed the sound processing (quick toggles); the app
  /// stores it for the profile and updates [audioProcessing]. Null: the
  /// toggles are not shown.
  final ValueChanged<AudioProcessing>? onAudioProcessing;

  /// Reads the system caption style; default [SystemCaptionStyle.read].
  final Future<SystemCaptionStyle?> Function()? captionStyleLoader;

  /// Called when the user picks a subtitle or audio track or changes a
  /// delay of an item with a [PlayRequest.seriesKey].
  final void Function(String seriesKey, TrackMemory memory)? onSubtitleMemory;

  /// Lets the user choose a subtitle file in a window of the system; null
  /// result: they closed it. Null: the player's own browser of files.
  final Future<String?> Function()? pickSubtitleFile;

  /// Brightness of the swipe gesture; default [ScreenBrightness.platform].
  final ScreenBrightness? screenBrightness;

  /// Wall clock for "ends at" (tests); default [DateTime.now].
  final DateTime Function()? clock;

  /// Rates of the speed panel and `[`/`]` (Twitch VODs: up to 3×).
  final List<double> speeds;

  /// Extra buttons at the end of the OSD top bar (Twitch: quality, chat).
  final List<Widget> Function(BuildContext context)? osdActions;

  /// A live stream (TWI-014): this bar replaces the scrubber, and there are
  /// no ±[seekStep] buttons. Seeking with keys stays within the cache
  /// unless [onLiveSeek] takes it (DVR over the whole window, TWI-025).
  final Widget Function(BuildContext context)? liveBar;

  /// False while seeking is not allowed (a live ad break); null: always.
  final bool Function()? canSeek;

  /// Live DVR (TWI-025): with [liveBar], seeks (←/→, double taps, the
  /// remote's rewind / fast-forward) go here as a step from the playhead
  /// instead of to the engine: ±[seekStep] a press, ±30 s every 0.3 s
  /// while ←/→ is held. Null: seeking stays within the player's cache.
  final ValueChanged<Duration>? onLiveSeek;

  /// "В эфир" from the keyboard or remote (End, the remote's "next"),
  /// with [liveBar].
  final VoidCallback? onGoLive;

  /// With [liveBar]: the bar has −/+ [seekStep] (DSN-047); null: never.
  final bool Function()? liveSkips;

  /// The system media session; default [SystemMediaSession.instance].
  final SystemMediaSession? mediaSession;

  /// How loud the person set the app: the film starts so and says what they
  /// change; null: every film starts at 100.
  final PlayerLoudness? loudness;

  /// DSN-075: on a TV, subtitles for the part heard again after a skip back.
  final bool captionsAfterSkip;

  /// DSN-064: opens the quick menu of the TV mode over the film, from the
  /// last tab of the TV sheet. Null: no such line.
  final VoidCallback? onQuickMenu;

  /// Picture-in-picture; default [SystemPip.instance].
  final SystemPip? pip;

  /// Pause when the app is hidden and not in a PiP window; null: on
  /// Android and iOS (a desktop window stays as the user left it).
  final bool? pauseInBackground;

  /// A TV (UI-014): the track panels open across the top with tabs a
  /// remote reaches; otherwise beside the picture, or as a bottom sheet
  /// on a phone-sized screen.
  final bool tvLayout;

  /// With [tvLayout]: the app's own choices on the panel, first from the
  /// left, in place of the subtitles and the sound (a stream has neither,
  /// DSN-072).
  final List<Widget> Function(BuildContext context, TvChoose choose)? tvActions;

  /// Whether a gamepad is what the person presses now; null: there is none.
  final ValueListenable<bool>? gamepad;

  /// «OK» of that gamepad is its right button, not the lower one.
  final bool gamepadOkRight;

  /// When [tvActions] may be others.
  final Listenable? tvChanges;

  /// The quick style of the subtitles tab changed the subtitle style; the
  /// app stores it and updates [subtitleSettings]. Null: no quick style.
  final ValueChanged<SubtitleSettings>? onSubtitleSettings;

  /// ↑/↓ with the OSD hidden jump to the previous / next chapter (a TV
  /// remote on a Twitch VOD, TWI-027) and the OSD stays hidden; off: they
  /// show the OSD. PageUp/PageDown jump to chapters either way.
  final bool arrowChapters;

  /// ↓ with nothing below it: the OSD hidden (unless [arrowChapters] takes
  /// it) or the focus on the timeline, the lowest row. Twitch on a TV opens
  /// its information panel (TWI-021); null: ↓ only shows the OSD.
  final VoidCallback? onArrowDown;

  /// A row above the scrubber, rebuilt with the playback state (Twitch:
  /// the chapter strip with game covers, TWI-027). Not shown with
  /// [liveBar].
  final Widget Function(BuildContext context, EngineState state)?
  timelineHeader;

  /// The app's sleep timer (PLAY-022), shared by all players; null: one of
  /// this player's own. Leaving the player cancels it.
  final SleepTimerController? sleepTimer;

  /// «В конце этой серии или фильма» is offered (off for Twitch).
  final bool sleepEndOfItem;

  /// The phone may vibrate with the sound (PLAY-023): a film or an episode.
  /// Whether it does is up to the settings in [FilmHaptics].
  final bool filmHaptics;

  /// Whether a video player is on screen (BUG-016): the app holds its
  /// banners and notice cards until it closes, so nothing covers the
  /// picture.
  static ValueListenable<bool> get anyOpen => _anyOpen;
  static final _anyOpen = ValueNotifier<bool>(false);
  static int _openCount = 0;

  /// Counts a player in or out. The flag changes after the current frame
  /// (players mount and unmount while the tree builds).
  static void _countOpen(int delta) {
    _openCount += delta;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) => _anyOpen.value = _openCount > 0);
    binding.scheduleFrame();
  }

  @override
  State<PlayerScreen> createState() => PlayerScreenState();
}

/// Public for tests.
class PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver
    implements SleepTimerHost {
  late final PlayerEngine engine;

  /// PLAY-DSK-003: an HDR film on Windows and macOS.
  final HdrWindow _hdr = HdrWindow();

  /// The sleep timer and «Вы ещё смотрите?» (PLAY-022).
  late final SleepTimerController sleepTimer;
  bool _ownSleepTimer = false;

  /// The level the user set while the film plays quieter than that: another
  /// app's sound ducks it, the sleep timer fades it, or both. Null when the
  /// engine plays at the user's level.
  double? _levelUnder;
  bool _ducked = false;
  double _sleepFactor = 1;

  /// How quiet the ducked film is.
  static const _duckFactor = 0.2;

  /// What the user set, also while the film is quieter (BUG-272).
  double get _userVolume => _levelUnder ?? engine.state.value.volume;

  /// The user's level becomes [level]; what is quieter stays quieter.
  void _applyVolume(double level) {
    _levelUnder = _ducked || _sleepFactor < 1 ? level : null;
    engine.setVolume(level * (_ducked ? _duckFactor : 1) * _sleepFactor);
  }

  void _setQuieter({bool? ducked, double? sleep}) {
    final level = _userVolume;
    if ((ducked ?? _ducked) == _ducked &&
        (sleep ?? _sleepFactor) == _sleepFactor) {
      return;
    }
    _ducked = ducked ?? _ducked;
    _sleepFactor = sleep ?? _sleepFactor;
    _applyVolume(level);
  }

  /// The timer paused this item at its end: no Up Next card for it.
  bool _sleepHeldEnd = false;
  ProgressReporter? _progress;
  late final UpNextController upNext;

  /// The height of the bar with the space under it, once laid out.
  final barHeight = ValueNotifier<double?>(null);

  /// The same of the sheet of a TV (DSN-068), which stands in its place.
  final sheetHeight = ValueNotifier<double?>(null);

  /// What the lower edge of the picture is covered by.
  double? get coveredHeight => _tvPanel && osd.panel != OsdPanel.none
      ? sheetHeight.value ?? barHeight.value
      : barHeight.value;

  /// What is playing now: [PlayerScreen.request] or an Up Next item.
  late PlayRequest request;
  late ProgressCallback _onProgress;
  Future<UpNextItem?> Function()? _loadNext;
  UpNextItem? _next;
  int _nextGeneration = 0;
  bool _endHandled = false;
  final OsdController osd = OsdController(autoHide: PaTokens.osdAutoHide);

  /// How the arrows of a remote look for a place (DSN-068); null elsewhere.
  late final TvThread? thread = !widget.tvLayout
      ? null
      : (TvThread(
          position: () => engine.state.value.position,
          duration: () => engine.state.value.duration,
          playing: () => engine.state.value.playing,
          seek: _seekQuietly,
          pause: _hold,
          resume: resume,
          step: widget.seekStep,
        )..addListener(_onThread));
  bool _threadOpen = false;

  void _onThread() {
    final open = thread!.open;
    if (open == _threadOpen) return;
    _threadOpen = open;
    osd.quiet = open;
    if (open) {
      osd.hide();
    } else if (!engine.state.value.playing && !thread!.goesOn) {
      // It stood still before: the controls of a pause are back.
      osd.show();
    }
  }

  /// DSN-075: null where nobody asked for it.
  late final CaptionsAfterSkip? _captions =
      !widget.captionsAfterSkip || !_tvPanel
      ? null
      : CaptionsAfterSkip(
          pick: (s) => captionsAfterSkipTrack(
            s.subtitleTracks,
            audioLanguage: s.audioTrack?.language,
            languages: subtitlePreferences.languages,
            sdhFirst: subtitlePreferences.sdhFirst,
          ),
          select: (track) => unawaited(engine.setSubtitleTrack(track)),
        );

  Future<void> _seekEngine(Duration target) {
    // Subtitles drawn into the picture are there already.
    // In a lower quality a track may be another stream of the server: a pause
    // in the middle of the line would be worse than the line missed.
    if (drawnSubtitle == null && _governor?.kbps == null) {
      _captions?.skip(engine.state.value, target);
    }
    final sought = engine.seek(target);
    _progress?.onSeek(target);
    return sought;
  }

  /// [seekTo] without the controls coming up.
  void _seekQuietly(Duration target) {
    if (_engineUnavailable || widget.canSeek?.call() == false) return;
    if (_endHandled && target >= engine.state.value.position) return;
    _seekEngine(target);
  }

  final FocusNode _rootFocus = FocusNode(debugLabel: 'player-root');
  final FocusNode _scrubberFocus = FocusNode(debugLabel: 'player-scrubber');
  final FocusNode _playFocus = FocusNode(debugLabel: 'player-play');
  bool _finished = false;

  /// BUG-112: the current item was reported watched when it was left from
  /// its ending.
  bool _watchedFromCredits = false;
  bool _subtitlesLoaded = false;

  /// Auto-selection of the subtitle track runs once per file, after its
  /// sidecars are in the track list (or after [_subtitleWait]).
  bool _autoSelectPending = false;

  /// The audio track of the file is still to be picked (PLAY-004): as soon
  /// as the engine lists the tracks.
  bool _audioSelectPending = false;
  Timer? _autoSelectTimer;
  int _subtitleGeneration = 0;
  static const _subtitleWait = Duration(milliseconds: 1500);

  /// System caption style (null: none on this platform).
  SystemCaptionStyle? systemCaptions;
  late Future<void> _captionsLoaded;

  /// Choice and delay made in this session, the item they were made in and
  /// its series: the item opened again and the next episode start with them.
  TrackMemory? _sessionMemory;
  int? _sessionItem;
  String? _sessionSeries;

  /// The app's window fills the screen, whoever made it (F here, F11, TV
  /// mode, the green button of a Mac).
  bool get _fullscreen => _isDesktop && windowFullscreen.value;

  /// The app's full screen (F11, TV mode) waits for the mini window to end.
  bool _miniFromFullscreen = false;

  /// So does the player's own; only where [SystemPip.leavesFullscreen].
  bool _miniFromOwnFullscreen = false;
  bool _enteringPip = false;

  /// Back called off a mini window that was still on its way (BUG-307).
  bool _callingOffPip = false;
  bool _closing = false;
  Offset? _doubleTapAt;
  PointerDeviceKind? _doubleTapKind;

  // ---- UI-013 OSD state ----------------------------------------------------

  /// How the picture fills the screen (zoom panel, Z key).
  final ValueNotifier<VideoZoom> zoom = ValueNotifier(VideoZoom.fit);

  /// Pinch zoom of the picture, [kMinPinchScale]..[kMaxPinchScale].
  final ValueNotifier<double> pinchScale = ValueNotifier(1.0);

  /// The live statistics overlay is shown.
  final ValueNotifier<bool> statsVisible = ValueNotifier(false);

  /// Brightness of the swipe, 0..1 (window brightness on Android, a dimming
  /// layer elsewhere).
  final ValueNotifier<double> brightness = ValueNotifier(1.0);
  late final ScreenBrightness _brightness;
  bool _brightnessChanged = false;

  /// The transient feedback pill (volume, brightness, seek, zoom).
  final ValueNotifier<OsdFeedback?> feedback = ValueNotifier(null);
  Timer? _feedbackTimer;

  /// The video is held: playing at 2× until released.
  final ValueNotifier<bool> holding = ValueNotifier(false);
  double? _rateBeforeHold;

  /// Wall clock for "ends at", refreshed while paused too.
  final ValueNotifier<DateTime> now = ValueNotifier(DateTime.now());
  Timer? _clockTimer;

  /// Double-tap seeks in a row add up ("+30 s").
  Duration _tapSeekTotal = Duration.zero;
  Timer? _tapSeekTimer;

  /// When a held ←/→ last seeked a live stream (TWI-025).
  DateTime? _lastLiveRepeat;

  /// One-finger vertical swipe or pinch in progress.
  _Gesture _gesture = _Gesture.none;
  Offset _gestureStart = Offset.zero;

  /// Where the last finger came down.
  Offset? _downAt;
  double _gestureFrom = 0;

  /// The credits segment the Up Next card was offered for.
  SkipSegment? _creditsOffered;

  /// The credits the Up Next card is shown for, if it is (BUG-084: its
  /// button says «Следующая серия» and it offers to skip only the credits
  /// when something follows them).
  SkipSegment? get creditsOffered => upNext.visible ? _creditsOffered : null;

  /// Asks [PlayRequest.refreshSkipSegments] while the season is analysed
  /// in the background (BUG-084).
  Timer? _segmentsTimer;

  /// Most refreshes per item (with the default period, ten minutes).
  static const _maxSegmentRefreshes = 40;

  /// Questions in the first [PlayerScreen.skipSegmentsRefresh].
  static const _earlySegmentPolls = 5;

  /// The segment an automatic skip counts down in and the position the
  /// count started at; segments already skipped automatically are not
  /// skipped again (the user went back into them).
  SkipSegment? _autoSegment;
  Duration _autoEntry = Duration.zero;

  /// Where the last automatic skip went.
  Duration? _autoJump;
  final Set<SkipSegment> _autoSkipped = {};

  final FocusNode _skipFocus = FocusNode(debugLabel: 'player-skip');

  /// Round the buttons of the Up Next card and of «Вы ещё смотрите?»: a
  /// remote moves inside them.
  final FocusNode _upNextFocus = _promptGroup('player-up-next');
  final FocusNode _askFocus = _promptGroup('player-still-watching');

  static FocusNode _promptGroup(String label) =>
      FocusNode(debugLabel: label, canRequestFocus: false, skipTraversal: true);

  /// The words of an error are on the screen.
  bool _failed = false;

  bool get _isDesktop =>
      !kIsWeb && (Platform.isLinux || Platform.isWindows || Platform.isMacOS);

  /// Systems with a menu bar, where ⌘ combinations are its shortcuts.
  static bool get _menuBarPlatform =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.iOS;

  // ---- PLAY-AND-008: media session and picture-in-picture -----------------

  late final MediaSessionClaim _sessionClaim;
  late final SystemPip pip;

  /// The device can show this player in a PiP window (the OSD button).
  bool pipSupported = false;

  /// BUG-094: the engine factory threw [PlayerEngineUnavailable] (this
  /// build has no libmpv, see [paPlayerAvailable]); the screen only says so
  /// and lets the user go back. Nothing else is set up.
  bool get engineUnavailable => _engineUnavailable;
  bool _engineUnavailable = false;

  @override
  void initState() {
    super.initState();
    final factory = widget.engineFactory ?? MediaKitEngine.create;
    try {
      engine = _hdr.wrap(factory)(video: true);
    } on PlayerEngineUnavailable catch (e) {
      debugPrint('PlayerScreen: $e');
      _engineUnavailable = true;
      return;
    }
    // The player of the same page in another quality: still turned.
    if (_turnedBy != null) _turnedBy = this;
    request = widget.request;
    _onProgress = widget.onProgress;
    if (widget.loudness case final loud?) {
      // A film muted before is no reason for this one to be silent.
      if (loud.value == 0) loud.value = loud.heard;
      if (loud.value != 100) engine.setVolume(loud.value);
      loud.addListener(_onLoudness);
    }
    _sessionClaim = (widget.mediaSession ?? SystemMediaSession.instance).claim(
      _onSessionCommand,
      debugLabel: 'video',
      controls: MediaSessionControls(
        // BUG-272: somebody is here, as with a key of the player.
        seekBy: ({required forward}) {
          sleepTimer.userInput();
          seekBy(forward ? widget.seekStep : -widget.seekStep);
        },
        canSeek: _menuCanSeek,
        openAudio: () => _menuPanel(OsdPanel.audio),
        openSubtitles: () => _menuPanel(OsdPanel.subtitles),
        changeVolume: (by) {
          sleepTimer.userInput();
          setVolume(_userVolume + by);
        },
        toggleMute: () {
          sleepTimer.userInput();
          toggleMute();
        },
      ),
    );
    pip = widget.pip ?? SystemPip.instance;
    pip.dismissals.addListener(_onPipDismissed);
    pip.active.addListener(_syncDimming);
    windowFullscreen.addListener(_onWindowFullscreen);
    if (_isDesktop) unawaited(openWindowFullscreen(this));
    if (_fullscreen) _syncDimming();
    _watchPip();
    _loadNext = widget.loadNext;
    _watchSkipSegments();
    upNext = UpNextController(
      onPlay: playNext,
      onAutoPlay: (next) => playNext(next, auto: true),
      countdown: widget.upNextCountdown,
      continuous: widget.continuousPlayback,
    );
    final sleep = widget.sleepTimer;
    _ownSleepTimer = sleep == null;
    sleepTimer = (sleep ?? SleepTimerController())..attach(this);
    _startProgress();
    engine.state.addListener(_onEngine);
    _startFilmHaptics();
    osd.addListener(_onOsd);
    upNext.addListener(_onUpNext);
    sleepTimer.addListener(_onAsking);
    widget.subtitleSettings?.addListener(_onSubtitleSettings);
    _applySubtitleRendering();
    widget.audioProcessing?.addListener(_applyAudioProcessing);
    _applyAudioProcessing();
    WidgetsBinding.instance.addObserver(this);
    _captionsLoaded = _loadCaptionStyle();
    _brightness = widget.screenBrightness ?? ScreenBrightness.platform();
    _readBrightness();
    now.value = _now();
    _clockTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => now.value = _now(),
    );
    _openCurrent();
    _fetchNext();
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  /// Asks once whether there is a PiP window at all; where it belongs to the
  /// engine ([SystemPip.overApp]), the button follows the engine.
  Future<void> _watchPip() async {
    final can = await pip.supported();
    if (!mounted || !can) return;
    if (!pip.overApp) {
      setState(() => pipSupported = true);
      return;
    }
    final player = engine;
    if (player is! SystemPipEngine) return;
    _systemPip = (player as SystemPipEngine).systemPip
      ..addListener(_onSystemPip);
    _onSystemPip();
  }

  ValueListenable<bool>? _systemPip;

  void _onSystemPip() {
    final can = _systemPip?.value ?? false;
    if (mounted && !_closing && can != pipSupported) {
      setState(() => pipSupported = can);
    }
  }

  bool get _live => widget.liveBar != null;

  /// The low panel of a TV instead of the bar (DSN-068). A broadcast has its
  /// own line of time and keeps the bar.
  bool get _tvPanel => widget.tvLayout;

  /// A phone's sheet and a window's panel stand where the prompts do: while
  /// one is open the prompts are away and the next episode waits (BUG-480).
  bool get _promptsWait => !_tvPanel && osd.panel != OsdPanel.none;

  /// The Up Next card also waits for the answer to «Вы ещё смотрите?»: one
  /// question at a time, and no next episode behind it.
  bool get _cardWaits => _promptsWait || sleepTimer.asking;

  /// The page of choices that was open last, while this film plays.
  late OsdPanel _tvLast = widget.tvActions == null
      ? OsdPanel.subtitles
      : OsdPanel.settings;

  /// The first thing to choose on it, right of the ring.
  final _tvActions = FocusNode(debugLabel: 'osd-tv-actions');

  /// The last button of the transport, before them.
  final _tvEdge = FocusNode(debugLabel: 'osd-tv-edge');

  /// «Skip» before them, while the playhead is in something to skip.
  final _tvSkip = FocusNode(debugLabel: 'osd-tv-skip');

  FocusNode get _tvFirst =>
      skipSegmentOf(engine.state.value) != null ? _tvSkip : _tvActions;

  /// What a TV offers to skip right now (DSN-068). The offer looks like the
  /// focus and «OK» takes it; after [_skipOfferTime] or «Back» it is gone and
  /// «OK» pauses again, the panel still has it.
  final skipOffer = ValueNotifier<SkipSegment?>(null);
  SkipSegment? _skipOffered;
  Timer? _skipOfferTimer;
  static const _skipOfferTime = Duration(seconds: 6);

  void _checkSkipOffer(EngineState s) {
    if (!_tvPanel) return;
    final seg = skipSegmentOf(s);
    if (seg == _skipOffered) return;
    _skipOffered = seg;
    if (seg == null && _tvSkip.hasFocus) _playFocus.requestFocus();
    _skipOfferTimer?.cancel();
    skipOffer.value = seg;
    _timeSkipOffer();
  }

  /// The seconds count while the offer is seen: not under the panel.
  void _timeSkipOffer() {
    _skipOfferTimer?.cancel();
    if (skipOffer.value == null || osd.visible) return;
    _skipOfferTimer = Timer(_skipOfferTime, _dropSkipOffer);
  }

  void _dropSkipOffer() {
    _skipOfferTimer?.cancel();
    skipOffer.value = null;
  }

  bool _menuCanSeek() {
    if (widget.canSeek?.call() == false) return false;
    return _live
        ? widget.onLiveSeek != null
        : engine.state.value.duration > Duration.zero;
  }

  /// Audio and Subtitles of the menu bar (UI-081): the panel opens, the
  /// same item closes it.
  Future<void> _menuPanel(OsdPanel panel) async {
    sleepTimer.userInput();
    if (playbackError != null) return;
    if (osd.panel == panel) return closePanel();
    if (pip.window && pip.active.value) await leaveMiniWindow();
    if (mounted && !_closing) osd.openPanel(panel);
  }

  /// Publishes the playback to the system: the media session's state and
  /// whether leaving the app enters PiP (only while a picture plays).
  void _syncSystem(EngineState s) {
    if (_closing) return;
    final r = request;
    _sessionClaim.update(
      MediaSessionInfo(
        kind: _live ? MediaSessionKind.live : MediaSessionKind.video,
        id: r.itemId ?? r.uri,
        title: r.title,
        subtitle: r.artist,
        album: r.album,
        artworkUri: r.artworkUri,
        outsideName: r.outsideName,
        duration: _live ? Duration.zero : s.duration,
        position: s.position,
        playing: s.playing,
        buffering: s.buffering,
        ended: _ended(s),
        rate: s.rate,
        hasNext: _next != null,
        // Only as a pair: alone it would take the place of the skips by
        // seconds on the lock screen of an iPhone (BUG-729).
        hasPrevious: _next != null && !_live && widget.canSeek?.call() != false,
        seekable: !_live && widget.canSeek?.call() != false,
      ),
    );
    // The engine may drop the size for a moment (a new surface when the
    // window resizes, a quality switch): keep the last known shape.
    final w = s.videoWidth ?? 0;
    final h = s.videoHeight ?? 0;
    if (w > 0 && h > 0) _videoSize = (w, h);
    final size = _videoSize;
    unawaited(
      pip.configure(
        autoEnter: s.playing && !s.completed && size != null,
        width: size?.$1,
        height: size?.$2,
      ),
    );
  }

  /// The last video size the engine reported (PiP window shape).
  (int, int)? _videoSize;

  /// A command from the notification, lock screen, headset or audio focus.
  void _onSessionCommand(MediaSessionCommand command, Duration? position) {
    if (!mounted || _closing || _echoesCardKey(command)) return;
    if (command != MediaSessionCommand.duck &&
        command != MediaSessionCommand.unduck) {
      sleepTimer.userInput();
    }
    switch (command) {
      case MediaSessionCommand.play:
        resume();
      case MediaSessionCommand.pause:
      case MediaSessionCommand.stop:
        _hold();
      case MediaSessionCommand.seek:
        if (position != null && widget.canSeek?.call() != false) {
          engine.seek(position);
          _progress?.onSeek(position);
        }
      case MediaSessionCommand.next:
        final next = _next;
        if (next != null) playNext(next);
      case MediaSessionCommand.previous:
        if (widget.canSeek?.call() != false && !_live) {
          engine.seek(Duration.zero);
          _progress?.onSeek(Duration.zero);
        }
      case MediaSessionCommand.duck:
        _setQuieter(ducked: true);
      case MediaSessionCommand.unduck:
        _setQuieter(ducked: false);
    }
  }

  /// When a key was pressed on the Up Next card.
  DateTime? _cardKeyAt;

  /// Windows gives a media key to the window and to its media panel. The
  /// card has taken the key: the panel's «pause» would stop the next episode,
  /// its «next» would skip it (BUG-353).
  bool _echoesCardKey(MediaSessionCommand command) {
    final at = _cardKeyAt;
    return at != null &&
        DateTime.now().difference(at) < const Duration(milliseconds: 500) &&
        switch (command) {
          MediaSessionCommand.play ||
          MediaSessionCommand.pause ||
          MediaSessionCommand.stop ||
          MediaSessionCommand.next ||
          MediaSessionCommand.previous => true,
          _ => false,
        };
  }

  /// The user closed the window with the video: it stops, as in other apps.
  void _onPipDismissed() {
    if (!mounted || _closing) return;
    // The film may be over: the next episode must not start by itself.
    upNext.stopCountdown();
    _hold();
    _progress?.report();
  }

  /// Enters PiP now (the OSD button); says so when it did not work.
  Future<void> enterPip() async {
    // BUG-094: no engine and none of the late fields; callers may still
    // reach these through a GlobalKey (the Twitch screens do).
    if (_engineUnavailable || _enteringPip || _callingOffPip) return;
    if (pip.overApp && pip.active.value) return pip.leave();
    final s = engine.state.value;
    final w = s.videoWidth ?? 0;
    final h = s.videoHeight ?? 0;
    if (w > 0 && h > 0) _videoSize = (w, h);
    osd.hide();
    _enteringPip = true;
    // The mini window is made of an ordinary one: on Linux the desktop
    // takes it off the full screen and nothing puts it back (BUG-233). A
    // Mac's leaves full screen itself (BUG-237).
    final small = pip.window && pip.active.value;
    if (_fullscreen && !small) {
      final own = ownsWindowFullscreen(this);
      _miniFromFullscreen = !own;
      if (pip.leavesFullscreen) {
        _miniFromOwnFullscreen = own;
        if (!own) keepWindowFullscreen();
      } else {
        await toggleFullscreen();
        // Closed or called off meanwhile: nobody would make the window
        // large again.
        if (!mounted || _callingOffPip) {
          _enteringPip = false;
          return;
        }
      }
    }
    final entered = await pip.enter(
      width: _videoSize?.$1,
      height: _videoSize?.$2,
    );
    _enteringPip = false;
    // Closed meanwhile: [dispose] puts the window back; called off:
    // [_callOffPip] does.
    if (entered || !mounted || _callingOffPip) return;
    _miniFromOwnFullscreen = false;
    await _restoreFullscreen();
    if (!mounted) return;
    osd.show();
    showFeedback(
      OsdFeedback(
        icon: Icons.picture_in_picture_alt_rounded,
        label: PlayerBarStrings.of(context).pictureInPictureFailed,
      ),
      time: const Duration(seconds: 3),
    );
  }

  /// Back before the mini window is there: the window becomes what it was.
  Future<void> _callOffPip() async {
    _callingOffPip = true;
    await leaveMiniWindow();
    _callingOffPip = false;
  }

  Future<void> _restoreFullscreen() async {
    if (!_miniFromFullscreen) return;
    _miniFromFullscreen = false;
    await restoreAppFullscreen(this);
  }

  /// A computer's mini window becomes the large one again.
  Future<void> leaveMiniWindow() async {
    final own = _miniFromOwnFullscreen;
    _miniFromOwnFullscreen = false;
    await pip.leave();
    await _restoreFullscreen();
    if (!mounted) return;
    _rootFocus.requestFocus();
    if (own && !_fullscreen) await toggleFullscreen();
  }

  DateTime _now() => (widget.clock ?? DateTime.now)();

  Future<void> _readBrightness() async {
    final v = await _brightness.read();
    if (!mounted || _brightnessChanged) return;
    brightness.value = v;
    setState(() {}); // dimsPicture may have changed
  }

  /// Chapters of what is playing: the app's (Twitch, probe), else the
  /// file's own.
  List<PlaybackChapter> chaptersOf(EngineState s) =>
      request.chapters ?? s.chapters;

  /// The skippable segment at the playhead, if any (never with
  /// [SkipMode.off]).
  SkipSegment? skipSegmentOf(EngineState s) => widget.skipMode == SkipMode.off
      ? null
      : skipSegmentAt(request.skipSegments, s.position);

  /// Whole seconds until the automatic skip of [seg] ([SkipMode.auto]),
  /// or null if none is counting down.
  int? autoSkipCountdown(SkipSegment seg, EngineState s) {
    if (widget.skipMode != SkipMode.auto || _autoSegment != seg) return null;
    final left = widget.autoSkipDelay - (s.position - _autoEntry);
    if (left <= Duration.zero) return null;
    return (left.inMilliseconds + 999) ~/ 1000;
  }

  /// Opens [request] in the engine with its subtitle delay, at [at] or
  /// where the request starts.
  Future<void> _openCurrent({Duration? at, bool play = true}) {
    _held = !play;
    _captions?.forget();
    _subtitleGeneration++;
    _autoSelectTimer?.cancel();
    _autoSelectPending = false;
    _audioSelectPending = true;
    // The first duration the engine reports after this loads the file's
    // subtitles (engines reset the duration when a file is opened).
    _subtitlesLoaded = false;
    // PLAY-017: a disc's languages for its unlabelled streams.
    final e0 = engine;
    if (e0 is StreamLanguageEngine) {
      (e0 as StreamLanguageEngine).setStreamLanguages(request.streamLanguages);
    }
    if (e0 is FileFactsEngine) {
      (e0 as FileFactsEngine).setFileFacts(request.fileFacts);
    }
    _followQuality();
    final opened = engine.open(
      [request.uri],
      start: at ?? Duration(milliseconds: request.startPositionMs),
      play: play,
      autoLoadSubtitles: request.subtitles == null,
    );
    // sub-delay is an option of the player, not of the file: set it for
    // every file, to the series' value or back to zero.
    final memory = _memoryFor(request);
    final delay = memory?.delay ?? Duration.zero;
    if (delay != engine.state.value.subtitleDelay) {
      engine.setSubtitleDelay(delay);
    }
    // The same for the audio delay (PLAY-004).
    final e = engine;
    final audioDelay = memory?.audioDelay ?? Duration.zero;
    if (e is AudioProcessingEngine &&
        audioDelay != engine.state.value.audioDelay) {
      (e as AudioProcessingEngine).setAudioDelay(audioDelay);
    }
    return opened;
  }

  /// Hands the profile's sound processing to the engine (PLAY-004).
  void _applyAudioProcessing() {
    final e = engine;
    if (e is! AudioProcessingEngine) return;
    (e as AudioProcessingEngine).setAudioProcessing(
      widget.audioProcessing?.value ?? const AudioProcessing(),
    );
  }

  /// The policy of the profile.
  TrackPolicy get trackPolicy => widget.trackPolicy ?? TrackPolicy();

  Future<void> _loadCaptionStyle() async {
    final loader = widget.captionStyleLoader ?? SystemCaptionStyle.read;
    SystemCaptionStyle? style;
    try {
      style = await loader();
    } catch (_) {
      style = null;
    }
    if (!mounted) return;
    if (style != systemCaptions) setState(() => systemCaptions = style);
  }

  void _onSubtitleSettings() {
    _applySubtitleRendering();
    if (mounted) setState(() {});
  }

  /// Tells an engine that draws subtitles itself (PLAY-006) whether ASS
  /// keeps its own style and how bright subtitles are over HDR.
  void _applySubtitleRendering() {
    final e = engine;
    if (e is! SubtitleRenderingEngine) return;
    final options = (widget.subtitleSettings?.value ?? const SubtitleSettings())
        .renderOptions;
    (e as SubtitleRenderingEngine).setSubtitleRendering(options);
  }

  /// The subtitle look now.
  SubtitleAppearance get subtitleAppearance =>
      (widget.subtitleSettings?.value ?? const SubtitleSettings()).resolve(
        systemCaptions,
      );

  /// What is remembered for [r]'s series: this session's choice if it is
  /// the same series, else what the app stored.
  TrackMemory? _memoryFor(PlayRequest r) {
    final key = r.seriesKey;
    if (_sessionItem == _item || (key != null && key == _sessionSeries)) {
      return _sessionMemory;
    }
    return r.subtitleMemory;
  }

  SubtitlePreferences get subtitlePreferences =>
      trackPolicy.subtitlePreferences(
        interface: [?systemCaptions?.locale, ...widget.subtitleLanguages],
        original: request.originalLanguage,
        captionsOn: systemCaptions?.enabled ?? false,
      );

  /// Audio languages to look for, best first (PLAY-004).
  List<String> get audioLanguages => trackPolicy.audioLanguages(
    interface: widget.subtitleLanguages,
    original: request.originalLanguage,
  );

  /// The track of the stream chosen in the menu of the disc (PLAY-018).
  static MediaTrack? _streamOf(List<MediaTrack> tracks, int? stream) =>
      stream == null
      ? null
      : tracks.where((t) => t.sourceId == stream).firstOrNull;

  /// Picks the audio track of the file just opened, once: the series'
  /// choice, else the policy. An automatic pick is not remembered.
  Future<void> _autoSelectAudio() async {
    if (!_audioSelectPending) return;
    final s = engine.state.value;
    if (s.audioTracks.isEmpty) return;
    // libmpv tells which stream a track is a moment after the track.
    if (request.audioStream != null &&
        engine is StreamLanguageEngine &&
        s.audioTracks.every((t) => t.sourceId == null)) {
      return;
    }
    _audioSelectPending = false;
    // What the viewer chose later counts more than the disc's menu.
    final picked = _sessionItem == _item ? _sessionMemory : null;
    if (_streamOf(s.audioTracks, request.audioStream) case final chosen?
        when picked?.audio == null) {
      if (chosen != s.audioTrack) await engine.setAudioTrack(chosen);
      return;
    }
    final pick = pickAudio(
      s.audioTracks,
      languages: audioLanguages,
      remembered: _memoryFor(request)?.audio,
    );
    if (pick != null && pick != s.audioTrack) {
      await engine.setAudioTrack(pick);
    }
  }

  /// The user picked an audio track in the panel: remembered for the
  /// series.
  Future<void> selectAudio(MediaTrack track) async {
    if (_engineUnavailable) return;
    _audioSelectPending = false;
    await engine.setAudioTrack(track);
    _remember(
      (_memoryFor(request) ?? const TrackMemory()).copyWith(
        audio: AudioChoice.of(track),
      ),
    );
  }

  /// The user picked a video stream in the video tab (UI-014). Not
  /// remembered: streams differ from file to file.
  Future<void> selectVideo(MediaTrack track) async {
    if (_engineUnavailable) return;
    final e = engine;
    if (e is! VideoTrackEngine) return;
    await (e as VideoTrackEngine).setVideoTrack(track);
  }

  // SRV-031: the quality of a film of the user's own server away from home.
  QualityGovernor? _governor;
  QualitySource? _governed;

  /// The file as it is.
  String? _fullUri;
  Timer? _qualityTimer;

  /// Seconds looked at; the film cannot stop while the app sleeps.
  Duration _qualityNow = Duration.zero;
  bool _qualityBusy = false;

  /// Follows [request]; called when another film takes its place too.
  void _followQuality() {
    final source = request.quality;
    if (identical(source, _governed)) return;
    _qualityTimer?.cancel();
    _governed = source;
    _governor = null;
    _fullUri = null;
    _qualitySubtitle = null;
    _drawnTrack = null;
    _wantedInner = null;
    _linesLost = false;
    if (source == null || _live) return;
    _fullUri = request.uri;
    _governor = QualityGovernor(fileKbps: source.fileKbps)..opened(_qualityNow);
    _qualityTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_lookAtQuality()),
    );
  }

  Future<void> _lookAtQuality() async {
    final source = _governed;
    final governor = _governor;
    final full = _fullUri;
    if (source == null || governor == null || full == null) return;
    // What opens here plays: not behind another app.
    if (_unseen) return;
    _qualityNow += const Duration(seconds: 1);
    if (_qualityBusy || _engineUnavailable || !mounted) return;
    _qualityBusy = true;
    try {
      final link = await source.link();
      if (!mounted || !identical(source, _governed) || _unseen) return;
      final s = engine.state.value;
      final error = s.error;
      if (governor.kbps != null && error != null) {
        // BUG-791: the network lost it, so the same quality opens again.
        if (error.code == PlaybackErrorCode.sourceAway &&
            (link.away || !link.known)) {
          if (!governor.lost(_qualityNow, link: link)) return;
          if (governor.kbps != null) {
            _wantedInner = _carriedSubtitle;
            _noLines = 0;
            await _openAgain();
            governor.opened(_qualityNow);
            return;
          }
        } else {
          governor.refused(_qualityNow, stays: null);
        }
        // The lower quality did not open: the film as it is.
        await _playQuality(full, inner: _qualitySubtitle);
        return;
      }
      if (await _keepSubtitles(s, governor, full)) return;
      final before = governor.kbps;
      final move = governor.sample(
        _qualityNow,
        playing: s.playing && !s.completed,
        buffering: s.buffering,
        // A player that does not show the subtitles of the lower quality:
        // whoever reads them keeps the file.
        link: _linesLost && before == null && _innerSubtitle(s) != null
            ? const QualityLink(away: false)
            : link,
      );
      if (move is! QualityTo) return;
      if (move.kbps == null) {
        await _playQuality(full, inner: _qualitySubtitle);
        return;
      }
      if (before == null) {
        _qualitySubtitle = _innerSubtitle(s);
        // Pictures (PGS, DVD) become a part of the video there.
        _drawnTrack =
            _qualitySubtitle != null && isBitmapSubtitle(s.subtitleTrack?.codec)
            ? s.subtitleTrack
            : null;
      }
      final audio = s.audioTracks.where((t) => !t.external).toList();
      final index = audio.indexWhere((t) => t.id == s.audioTrack?.id);
      final String? uri;
      try {
        uri = await source.uriAt(
          move.kbps!,
          // The lower quality has one audio track, the chosen one: the next
          // step takes the same.
          audio: before == null ? (index < 0 ? null : index) : _qualityAudio,
          subtitle: _qualitySubtitle,
        );
      } catch (e) {
        debugPrint('Quality away from home not reached: ${e.runtimeType}');
        governor.missed(_qualityNow, stays: before);
        return;
      }
      if (!mounted || !identical(source, _governed)) return;
      if (_unseen) {
        governor.missed(_qualityNow, stays: before);
        return;
      }
      if (uri == null) {
        governor.refused(_qualityNow, stays: before);
        return;
      }
      if (before == null) _qualityAudio = index < 0 ? null : index;
      debugPrint(
        'Quality away from home: ${move.kbps} kbit/s '
        '(link ${link.kbps ?? '?'} kbit/s)',
      );
      await _playQuality(uri, inner: _carriedSubtitle);
    } catch (e) {
      debugPrint('Quality away from home not changed: $e');
    } finally {
      _qualityBusy = false;
    }
  }

  /// The audio track of the file that the lower quality carries.
  int? _qualityAudio;

  /// The subtitles inside the file that the lower quality carries, by their
  /// position; null: none were read.
  int? _qualitySubtitle;

  /// Those subtitles, when they are pictures drawn into the lower quality.
  MediaTrack? _drawnTrack;

  /// Their position in the lower quality; null: no track of it.
  int? get _carriedSubtitle =>
      _qualitySubtitle == null || _drawnTrack != null ? null : 0;

  /// The subtitles that are a part of the video now, not a track of it.
  MediaTrack? get drawnSubtitle =>
      _fullUri == null || request.uri == _fullUri ? null : _drawnTrack;

  /// The person wants other subtitles, or none: the same quality again,
  /// without the drawn ones.
  Future<void> _dropDrawnSubtitle() async {
    final source = _governed;
    final full = _fullUri;
    final kbps = _governor?.kbps;
    _drawnTrack = null;
    _qualitySubtitle = null;
    if (source == null || full == null || kbps == null) return;
    String? uri;
    var reached = true;
    try {
      uri = await source.uriAt(kbps, audio: _qualityAudio);
    } catch (e) {
      reached = false;
      debugPrint('Quality away from home without subtitles: ${e.runtimeType}');
    }
    if (!mounted || !identical(source, _governed)) return;
    if (!reached) {
      _governor?.missed(_qualityNow, stays: null);
    } else if (uri == null) {
      _governor?.refused(_qualityNow, stays: null);
    }
    await _playQuality(uri ?? full);
  }

  /// The subtitles to show in what was just opened, by their position.
  int? _wantedInner;

  /// Seconds the lower quality has played without its subtitles.
  int _noLines = 0;

  /// This player does not find them there.
  bool _linesLost = false;

  static List<MediaTrack> _innerSubtitles(EngineState s) =>
      s.subtitleTracks.where((t) => !t.external).toList();

  /// The position of the subtitles inside the file that are read now.
  static int? _innerSubtitle(EngineState s) {
    final id = s.subtitleTrack?.id;
    final at = _innerSubtitles(s).indexWhere((t) => t.id == id);
    return at < 0 ? null : at;
  }

  /// After a change of quality the same subtitles go on. True: they cannot,
  /// and the film plays as it is again.
  Future<bool> _keepSubtitles(
    EngineState s,
    QualityGovernor governor,
    String full,
  ) async {
    final wanted = _wantedInner;
    if (wanted == null || _autoSelectPending || !s.playing || s.buffering) {
      return false;
    }
    final inner = _innerSubtitles(s);
    if (wanted < inner.length) {
      _wantedInner = null;
      await engine.setSubtitleTrack(inner[wanted]);
      return false;
    }
    if (governor.kbps == null || ++_noLines < 5) return false;
    _linesLost = true;
    governor.refused(_qualityNow, stays: null);
    await _playQuality(full, inner: _qualitySubtitle);
    return true;
  }

  Future<void> _playQuality(String uri, {int? inner}) async {
    if (uri == request.uri) return;
    _wantedInner = inner;
    _noLines = 0;
    final at = engine.state.value.position;
    final from = at > Duration.zero
        ? at.inMilliseconds
        : request.startPositionMs;
    setState(() => request = request.withUri(uri, startPositionMs: from));
    _retryAt = null;
    await _openCurrent(play: !_held);
    _governor?.opened(_qualityNow);
  }

  /// The user picked another angle of a disc title in the video tab
  /// (PLAY-017): the title reopens at the same position with that
  /// angle's files.
  Future<void> selectAngle(String uri) async {
    if (_engineUnavailable) return;
    if (uri == request.uri || !request.angles.contains(uri)) return;
    final at = engine.state.value.position;
    setState(() {
      request = request.withUri(uri, startPositionMs: at.inMilliseconds);
    });
    _retryAt = null;
    await _openCurrent();
  }

  /// Where panels open on this screen (UI-014).
  OsdPanelPlacement panelPlacement(Size size) {
    if (_tvPanel) return OsdPanelPlacement.sheet;
    if (widget.tvLayout) return OsdPanelPlacement.corner;
    return size.shortestSide < 600
        ? OsdPanelPlacement.bottom
        : OsdPanelPlacement.side;
  }

  /// Shifts the sound; positive: later. Limited to
  /// ±[TrackMemory.maxAudioDelayMs]; remembered for the series.
  Future<void> setAudioDelay(Duration delay) async {
    if (_engineUnavailable) return;
    final e = engine;
    if (e is! AudioProcessingEngine) return;
    final ms = delay.inMilliseconds.clamp(
      -TrackMemory.maxAudioDelayMs,
      TrackMemory.maxAudioDelayMs,
    );
    final d = Duration(milliseconds: ms);
    await (e as AudioProcessingEngine).setAudioDelay(d);
    _remember(
      (_memoryFor(request) ?? const TrackMemory()).copyWith(audioDelay: d),
    );
  }

  /// The audio panel's quick toggles changed the sound processing.
  void changeAudioProcessing(AudioProcessing processing) {
    if (_engineUnavailable) return;
    final report = widget.onAudioProcessing;
    if (report != null) {
      report(processing);
    } else {
      final e = engine;
      if (e is AudioProcessingEngine) {
        (e as AudioProcessingEngine).setAudioProcessing(processing);
      }
    }
  }

  /// Loads the sidecars of the file just opened and schedules the
  /// auto-selection of a track.
  Future<void> _loadSubtitles() async {
    final generation = _subtitleGeneration;
    final r = request;
    // PLAY-004: the audio first, so the sound is right from the start and
    // the subtitle pick sees the audio language.
    await _autoSelectAudio();
    if (!mounted || generation != _subtitleGeneration) return;
    for (final sub in r.subtitles ?? const <ExternalSubtitle>[]) {
      await engine.addSubtitle(sub);
      if (generation != _subtitleGeneration) return;
    }
    if (r.subtitleUri != null) {
      // An explicit file of the request: shown as is.
      await engine.addExternalSubtitle(r.subtitleUri!);
      return;
    }
    if (!mounted || generation != _subtitleGeneration) return;
    _autoSelectPending = true;
    _autoSelectTimer?.cancel();
    _autoSelectTimer = Timer(
      (r.subtitles ?? const []).isEmpty
          ? const Duration(milliseconds: 300)
          : _subtitleWait,
      _autoSelect,
    );
    _checkSidecarsListed();
  }

  /// Auto-selects as soon as every sidecar is in the track list.
  void _checkSidecarsListed() {
    final subs = request.subtitles;
    if (!_autoSelectPending || subs == null || subs.isEmpty) return;
    final titles = {for (final t in engine.state.value.subtitleTracks) t.title};
    if (subs.every((s) => titles.contains(s.title))) _autoSelect();
  }

  Future<void> _autoSelect() async {
    if (!_autoSelectPending) return;
    _autoSelectPending = false;
    _autoSelectTimer?.cancel();
    final generation = _subtitleGeneration;
    await _captionsLoaded;
    if (!mounted || _closing || generation != _subtitleGeneration) return;
    await _autoSelectAudio();
    if (!mounted || _closing || generation != _subtitleGeneration) return;
    // They are in the video already.
    if (drawnSubtitle != null) return;
    final s = engine.state.value;
    final picked = _sessionItem == _item ? _sessionMemory : null;
    final chosen = picked?.choice != null
        ? null
        : request.subtitleStream == 0
        ? MediaTrack.off
        : _streamOf(s.subtitleTracks, request.subtitleStream);
    if (chosen != null) return engine.setSubtitleTrack(chosen);
    final pick = pickSubtitle(
      s.subtitleTracks,
      preferences: subtitlePreferences,
      remembered: _memoryFor(request)?.choice,
      audioLanguage: s.audioTrack?.language,
    );
    if (pick != null) await engine.setSubtitleTrack(pick);
  }

  /// The user picked a subtitle track (or off) in the panel.
  Future<void> selectSubtitle(MediaTrack track) async {
    if (_engineUnavailable) return;
    _captions?.forget();
    if (drawnSubtitle case final drawn?) {
      if (track == drawn) return;
      // Chosen again when the film opens without the drawn ones.
      _remember(
        (_memoryFor(request) ?? const TrackMemory()).copyWith(
          choice: SubtitleChoice.of(track),
        ),
      );
      await _dropDrawnSubtitle();
      return;
    }
    _autoSelectPending = false;
    _autoSelectTimer?.cancel();
    // SRV-031: the person decides, also in the lower quality.
    _wantedInner = null;
    if (_governor?.kbps != null &&
        (track.external || track.id == MediaTrack.off.id)) {
      _qualitySubtitle = null;
    }
    await engine.setSubtitleTrack(track);
    _remember(
      (_memoryFor(request) ?? const TrackMemory()).copyWith(
        choice: SubtitleChoice.of(track),
      ),
    );
  }

  /// The user loaded a subtitle file from the panel.
  Future<void> addSubtitleFile(String path) async {
    if (_engineUnavailable) return;
    if (drawnSubtitle != null) await _dropDrawnSubtitle();
    _autoSelectPending = false;
    _autoSelectTimer?.cancel();
    await engine.addExternalSubtitle(path);
  }

  bool _pickingSubtitle = false;

  /// Goes up with every item: [request] itself also changes within one.
  int _item = 0;

  /// «Load from file» through [PlayerScreen.pickSubtitleFile].
  Future<void> pickSubtitleFile() async {
    final pick = widget.pickSubtitleFile;
    if (pick == null || _pickingSubtitle) return;
    _pickingSubtitle = true;
    final item = _item;
    String? path;
    var failed = false;
    try {
      path = await pick();
    } on Object catch (e) {
      debugPrint('PlayerScreen: no subtitle file: $e');
      failed = true;
    } finally {
      _pickingSubtitle = false;
    }
    // The film went on meanwhile: the file is not for the next episode.
    if (!mounted || _closing || item != _item) return;
    if (path == null && !failed) return;
    // The line stands in the middle of the picture, under the sheet.
    if (osd.panel != OsdPanel.none) closePanel();
    if (path != null && isSubtitleFileName(path)) return addSubtitleFile(path);
    final bar = PlayerBarStrings.of(context);
    showFeedback(
      OsdFeedback(
        icon: Icons.subtitles_off_outlined,
        label: failed ? bar.fileNotOpened : bar.notSubtitles,
      ),
      time: const Duration(seconds: 3),
    );
  }

  /// A subtitle downloaded by «Найти субтитры» (PLAY-008): loaded,
  /// selected and remembered for the series like a pick from the list.
  Future<void> addDownloadedSubtitle(ExternalSubtitle subtitle) async {
    if (_engineUnavailable) return;
    if (drawnSubtitle != null) await _dropDrawnSubtitle();
    _autoSelectPending = false;
    _autoSelectTimer?.cancel();
    await engine.addSubtitle(subtitle, select: true);
    final track = engine.state.value.subtitleTrack;
    if (track != null && !track.isOff) {
      _remember(
        (_memoryFor(request) ?? const TrackMemory()).copyWith(
          choice: SubtitleChoice.of(track),
        ),
      );
    }
  }

  /// Shifts subtitles; positive: later. Limited to
  /// ±[TrackMemory.maxDelayMs].
  Future<void> setSubtitleDelay(Duration delay) async {
    if (_engineUnavailable) return;
    final ms = delay.inMilliseconds.clamp(
      -TrackMemory.maxDelayMs,
      TrackMemory.maxDelayMs,
    );
    final d = Duration(milliseconds: ms);
    await engine.setSubtitleDelay(d);
    _remember((_memoryFor(request) ?? const TrackMemory()).copyWith(delay: d));
  }

  void _remember(TrackMemory memory) {
    final key = request.seriesKey;
    _sessionMemory = memory;
    _sessionItem = _item;
    _sessionSeries = key;
    if (key != null) widget.onSubtitleMemory?.call(key, memory);
  }

  void _startProgress() {
    _progress = ProgressReporter(
      engine: engine,
      onProgress: _onProgress,
      interval: widget.progressInterval,
    );
  }

  /// Asks for the item after the current one; a late answer for an item
  /// that is no longer playing is dropped.
  Future<void> _fetchNext() async {
    _next = null;
    final load = _loadNext;
    if (load == null) return;
    final generation = ++_nextGeneration;
    UpNextItem? next;
    try {
      next = await load();
    } catch (_) {
      next = null;
    }
    if (!mounted || generation != _nextGeneration) return;
    // The bar's «next» appears with it.
    setState(() => _next = next);
    if (next != null &&
        _endHandled &&
        !_sleepHeldEnd &&
        !upNext.visible &&
        !_closing) {
      upNext.show(next);
    }
  }

  /// The item played to its end. libmpv also says «completed» when it can
  /// read no more (the share or the drive is gone, BUG-233): that is an end
  /// only near the duration, which some files overstate a little. Once
  /// ended, it stays so until the engine plays again (seeking back).
  bool _ended(EngineState s) =>
      s.completed &&
      s.duration > Duration.zero &&
      (_endHandled || _live || s.nearEnd);

  /// The source was lost in the middle of the item.
  bool _brokeOff(EngineState s) =>
      s.completed && !s.playing && s.duration > Duration.zero && !_ended(s);

  /// Why playback cannot go on, for the screen: the engine's error, or the
  /// source lost in the middle.
  PlaybackError? get playbackError {
    final s = engine.state.value;
    return s.error ??
        (_brokeOff(s)
            ? const PlaybackError(PlaybackErrorCode.interrupted)
            : null);
  }

  /// PLAY-023: null when this player or its engine does not take part.
  FilmHapticsSession? _filmHaptics;
  bool _foreground = true;

  void _startFilmHaptics() {
    final e = engine;
    if (!widget.filmHaptics || e is! SoundLevelsEngine) return;
    final sound = (e as SoundLevelsEngine).soundLevels;
    if (sound == null) return;
    _filmHaptics = FilmHapticsSession(source: sound);
    pip.active.addListener(_syncFilmHaptics);
  }

  void _syncFilmHaptics() {
    final s = engine.state.value;
    _filmHaptics?.update(
      playing: s.playing && !s.buffering && !s.completed,
      rate: s.rate,
      foreground: _foreground,
      pictureInPicture: pip.active.value,
    );
  }

  /// How the source of a film that stopped is asked (BUG-802).
  @visibleForTesting
  static Future<SourceAnswer> Function(String uri) ask = askSource;
  static const _askEvery = Duration(seconds: 5);

  /// So long the film waits for its source by itself.
  static const _askFor = Duration(minutes: 30);
  Timer? _sourceTimer;
  bool _asksSource = false;
  Duration _sourceWaited = Duration.zero;

  /// Where the film went on by itself the last time, and how many times it
  /// was opened again there.
  Duration? _wentOnAt;
  int _reopened = 0;

  /// A film its source gives, which stops at the same place so many times, is
  /// broken; one that does not open at all gets fewer tries (BUG-804).
  static const _maxReopened = 4;
  static const _maxOpened = 2;

  void _forgetSource() {
    _sourceTimer?.cancel();
    _sourceTimer = null;
    _sourceWaited = Duration.zero;
    _wentOnAt = null;
    _reopened = 0;
  }

  /// Nobody sees the film: it must not start behind another app.
  bool get _unseen => _pausesInBackground && !_foreground && !pip.active.value;

  /// The network took the film away: as soon as its source gives it again,
  /// it goes on by itself, as if «Try again» was pressed (BUG-802).
  void _watchSource() {
    final code = playbackError?.code;
    final lost =
        !_live &&
        !_closing &&
        request.uri.startsWith('http') &&
        (code == PlaybackErrorCode.interrupted ||
            // A lower quality that does not open has its own way back.
            _governor?.kbps == null &&
                (code == PlaybackErrorCode.sourceAway || _mayBeNetwork));
    if (!lost) {
      _sourceTimer?.cancel();
      _sourceTimer = null;
      if (code == null && engine.state.value.playing) {
        _sourceWaited = Duration.zero;
        final before = _wentOnAt;
        if (before != null &&
            engine.state.value.position - before >
                const Duration(seconds: 10)) {
          _wentOnAt = null;
          _reopened = 0;
        }
      }
      return;
    }
    if (_sourceTimer != null || _asksSource || _sourceWaited >= _askFor) return;
    final pause = _askEvery * (1 << _reopened);
    _sourceWaited += pause;
    _sourceTimer = Timer(pause, _askAgain);
  }

  /// The network may have come back just when mpv gave the file up: it then
  /// says the file is bad.
  bool get _mayBeNetwork {
    final error = playbackError;
    return error != null && worthAsking(error, request.uri);
  }

  Future<void> _askAgain() async {
    _sourceTimer = null;
    if (_unseen) return;
    _asksSource = true;
    final uri = request.uri;
    final answer = await ask(uri);
    _asksSource = false;
    if (!mounted || _closing || _unseen) return;
    final code = playbackError?.code;
    if (uri == request.uri && code != null) {
      final lost =
          code == PlaybackErrorCode.interrupted ||
          code == PlaybackErrorCode.sourceAway;
      if (!lost && answer == SourceAnswer.refuses) return;
      // The engine has asked the source itself.
      if (code == PlaybackErrorCode.sourceAway) _reopened = 0;
      if (answer != SourceAnswer.gives) {
        _reopened = 0;
      } else {
        // The source is there and the film stops at the same place again:
        // the file is broken, not the network.
        final at = engine.state.value.position;
        final before = _wentOnAt;
        if (before == null ||
            (at - before).abs() >= const Duration(seconds: 10)) {
          _reopened = 0;
        }
        if (_reopened >= (lost ? _maxReopened : _maxOpened)) return;
        _reopened++;
        _wentOnAt = at;
        _governor?.opened(_qualityNow);
        await _openAgain();
      }
    }
    if (mounted) _watchSource();
  }

  void _onEngine() {
    final s = engine.state.value;
    // An error does not go away with the controls: their timer stands still,
    // whatever the engine says about playing.
    final failed = playbackError != null;
    osd.playing = s.playing && !failed;
    if (_failed && !failed) _focusAfterFrame();
    _failed = failed;
    _watchSource();
    _captions?.tick(s);
    _syncFilmHaptics();
    _syncSystem(s);
    if (!_subtitlesLoaded && s.duration > Duration.zero) {
      _subtitlesLoaded = true;
      _loadSubtitles();
    } else if (_audioSelectPending &&
        _subtitlesLoaded &&
        s.audioTracks.isNotEmpty) {
      // The tracks came after the duration.
      _autoSelectAudio();
    }
    _checkSidecarsListed();
    final ended = _ended(s);
    if (ended && !_finished) {
      _finished = true;
      _progress?.report(position: s.duration);
      osd.show();
      widget.onFinished?.call();
    }
    _sleepProgress(s, ended);
    if (failed && !ended) {
      upNext.hide();
      return;
    }
    _checkCredits(s, ended);
    // BUG-233: a pause during the credits is a pause of the countdown too.
    if (!ended) {
      s.playing && !_cardWaits
          ? upNext.resumeCountdown()
          : upNext.pauseCountdown();
    }
    _checkSkipOffer(s);
    if (!ended) _checkAutoSkip(s);
    if (ended && !_endHandled) {
      _endHandled = true;
      // PLAY-022: «в конце серии» pauses here, without Up Next.
      _sleepHeldEnd = !_closing && sleepTimer.itemEnded();
      final next = _next;
      if (next != null && !_closing && !_sleepHeldEnd) {
        if (_promptsWait) closePanel();
        // BUG-503: a countdown the credits started goes on (some engines
        // report a pause just before the end).
        upNext.counts(next) ? upNext.resumeCountdown() : upNext.show(next);
        if (sleepTimer.asking) upNext.pauseCountdown();
      }
    } else if (!ended && _endHandled) {
      // Played again or seeking back: the card is no longer relevant.
      _endHandled = false;
      _sleepHeldEnd = false;
      upNext.hide();
    }
  }

  /// Time to the end of the item for «в конце серии» (PLAY-022).
  void _sleepProgress(EngineState s, bool ended) {
    if (_closing) return;
    if (_live || s.duration <= Duration.zero) {
      sleepTimer.itemProgress(null, playing: s.playing);
      return;
    }
    final rate = s.rate <= 0 ? 1.0 : s.rate;
    final left = ended ? Duration.zero : remainingOf(s);
    sleepTimer.itemProgress(
      Duration(milliseconds: (left.inMilliseconds / rate).round()),
      playing: s.playing && !ended,
    );
  }

  // ---- PLAY-022: sleep timer -------------------------------------------------

  /// The sleep timer ran out or nobody answered «Вы ещё смотрите?»: pause,
  /// save, no Up Next.
  @override
  void sleepPause() {
    if (_engineUnavailable) return;
    if (!mounted || _closing) return;
    upNext.hide();
    if (_ended(engine.state.value)) _sleepHeldEnd = true;
    _hold();
    _progress?.report();
    osd.show();
  }

  /// The fade before the pause: [factor] of the user's volume.
  @override
  void sleepFade(double factor) {
    if (_engineUnavailable) return;
    if (!mounted || _closing) return;
    _setQuieter(sleep: math.min(factor, 1));
  }

  /// «Пауза» in «Вы ещё смотрите?».
  void stillWatchingPause() {
    if (_engineUnavailable) return;
    _hold();
    _progress?.report();
    osd.show();
  }

  /// Whether «в конце серии» is offered here.
  bool get sleepEndOfItem => widget.sleepEndOfItem && !_live;

  /// During the credits (a [SkipKind.credits] segment) the Up Next card
  /// comes up early, as on tvOS; leaving the credits backwards hides it.
  void _checkCredits(EngineState s, bool ended) {
    if (ended) return;
    final seg = skipSegmentOf(s);
    final credits = seg?.kind == SkipKind.credits ? seg : null;
    if (credits == null) {
      if (_creditsOffered != null) {
        _creditsOffered = null;
        // Its last moment may come before «completed» (BUG-503).
        if (upNext.visible && !_endHandled && !s.nearEnd) upNext.hide();
      }
      return;
    }
    if (credits == _creditsOffered) return;
    final next = _next;
    if (next == null || _closing || sleepTimer.holdsUpNext) return;
    _creditsOffered = credits;
    upNext.show(next);
  }

  /// [SkipMode.auto] and [SkipMode.instant]: skips the segment at the
  /// playhead once it is due. Only while playing, once per segment.
  void _checkAutoSkip(EngineState s) {
    final mode = widget.skipMode;
    if (mode != SkipMode.auto && mode != SkipMode.instant) return;
    final seg = skipSegmentOf(s);
    if (seg == null) {
      _autoSegment = null;
      return;
    }
    if (_autoSkipped.contains(seg) || _closing) return;
    if (_autoSegment != seg) {
      _autoSegment = seg;
      _autoEntry = s.position;
    }
    // Opened inside the credits: the viewer wants to see them. Skipped at
    // once, the item would only flash up and be over (BUG-480).
    final start = Duration(milliseconds: request.startPositionMs);
    if (seg.kind == SkipKind.credits && start >= seg.start && start < seg.end) {
      return;
    }
    if (!s.playing) return;
    // Standing on the place asked for, the file may still be opening or the
    // jump before this one be under way: a seek now is lost (BUG-480).
    if (s.position == _autoJump || s.position == start) return;
    if (mode == SkipMode.auto &&
        s.position - _autoEntry < widget.autoSkipDelay) {
      return;
    }
    // Credits up to the end: on to the next item if there is one.
    final next = _next;
    final toEnd =
        s.duration > Duration.zero &&
        s.duration - seg.end <= const Duration(seconds: 5);
    final goesOn =
        seg.kind == SkipKind.credits &&
        toEnd &&
        next != null &&
        !next.franchise &&
        !sleepTimer.holdsUpNext;
    // A question is open: the next item waits for the answer, as its card.
    if (goesOn && _cardWaits) return;
    _autoSkipped.add(seg);
    _autoSegment = null;
    if (goesOn) {
      playNext(next, auto: true);
      return;
    }
    if (widget.canSeek?.call() == false) return;
    _autoJump = seg.end;
    engine.seek(seg.end);
    _progress?.onSeek(seg.end);
  }

  /// Switches the player to [next] (Up Next): the old item gets its final
  /// report, the new one its own progress callback.
  ///
  /// [auto]: Up Next went on by itself (PLAY-022 counts these for «Вы ещё
  /// смотрите?»).
  void playNext(UpNextItem next, {bool auto = false}) {
    if (_engineUnavailable) return;
    if (_closing || !mounted) return;
    _item++;
    // BUG-233: however it was started, the card has done its work; its
    // countdown would open the same item again.
    upNext.hide();
    _next = null;
    _retryAt = null;
    _forgetSource();
    if (auto) sleepTimer.autoAdvanced();
    _markWatchedFromCredits();
    _progress?.close(atEnd: _watchedFromCredits);
    _progress = null;
    next.onStart?.call();
    final old = request.trickplay;
    if (!identical(old, next.request.trickplay)) old?.dispose();
    setState(() {
      request = next.request;
      _onProgress = next.onProgress;
      _loadNext = next.loadNext;
      _finished = false;
      _watchedFromCredits = false;
      _endHandled = false;
      _sleepHeldEnd = false;
      _creditsOffered = null;
      _autoSegment = null;
      _autoJump = null;
      _autoSkipped.clear();
    });
    _watchSkipSegments();
    pinchScale.value = 1.0;
    final generation = ++_nextGeneration;
    _openCurrent().then((_) {
      if (mounted && !_closing && generation == _nextGeneration) {
        _startProgress();
        _fetchNext();
      }
    });
    osd.show();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Inactive: a call banner or Control Center, the film is still there.
    _foreground =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    _syncFilmHaptics();
    if (state == AppLifecycleState.resumed) {
      // The caption settings may have changed while the app was away.
      _captionsLoaded = _loadCaptionStyle();
      _watchSource();
      return;
    }
    // Backgrounded, hidden or about to be killed: save now.
    _progress?.report();
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _pauseIfBackground();
    }
    if (state != AppLifecycleState.inactive) upNext.stopCountdown();
  }

  bool get _pausesInBackground =>
      widget.pauseInBackground ??
      (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

  /// The app left the screen without a PiP window: nobody sees the video.
  void _pauseIfBackground() {
    if (!_pausesInBackground || _closing || pip.active.value) return;
    if (!engine.state.value.playing) return;
    debugPrint('player: paused in the background (no PiP)');
    _hold();
  }

  void _onOsd() {
    if (!mounted) return;
    _timeSkipOffer();
    _countOrWait();
    final primary = FocusManager.instance.primaryFocus;
    // BUG-066: the OSD showing or hiding moves focus only inside the player.
    // Focus elsewhere on the screen (the Twitch chat input beside the video)
    // stays where the user put it.
    if (!_focusIsOurs(primary)) return;
    // The buttons of an error and of a question do not go with the controls.
    if (playbackError != null || _upNextFocus.hasFocus || _askFocus.hasFocus) {
      return;
    }
    if (!osd.visible) {
      // Never keep focus on invisible buttons.
      if (_focusCard()) return;
      if (primary != _rootFocus) _rootFocus.requestFocus();
    } else if (osd.panel == OsdPanel.none &&
        (primary == _rootFocus || primary == null)) {
      if (!_focusCard()) _scrubberFocus.requestFocus();
    }
  }

  void _countOrWait() {
    if (_cardWaits) {
      upNext.pauseCountdown();
    } else if (_endHandled || engine.state.value.playing) {
      upNext.resumeCountdown();
    }
  }

  /// A remote stands on the Up Next card while it is there.
  bool _focusCard() {
    if (!widget.tvLayout ||
        !upNext.visible ||
        sleepTimer.asking ||
        osd.panel != OsdPanel.none) {
      return false;
    }
    final first = _upNextFocus.traversalDescendants.firstOrNull;
    first?.requestFocus();
    return first != null;
  }

  void _onUpNext() {
    if (!upNext.visible && _upNextFocus.hasFocus) _focusAfterFrame();
  }

  void _onAsking() {
    if (!mounted) return;
    _countOrWait();
    if (!sleepTimer.asking && _askFocus.hasFocus) _focusAfterFrame();
  }

  /// The button that had the focus is going: the player gets it back.
  void _focusAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _closing || playbackError != null) return;
      if (!_focusIsOurs(FocusManager.instance.primaryFocus)) return;
      if (_focusCard()) return;
      (osd.visible ? _scrubberFocus : _rootFocus).requestFocus();
    });
  }

  /// A key while the focus is on a button of [group] (the Up Next card, «Вы
  /// ещё смотрите?»): the arrows move among its buttons, OK presses the one
  /// that is lit. Null: not a key of these. [below] goes on from the lowest
  /// button down.
  KeyEventResult? _promptKey(
    FocusNode group,
    KeyEvent e, {
    VoidCallback? below,
  }) {
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA) {
      // Ignored here: the button itself answers. A held key says it once.
      return e is KeyRepeatEvent
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    final buttons = group.traversalDescendants.toList();
    final at = buttons.indexWhere((n) => n.hasFocus);
    if (at < 0) return null;
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight) {
      final to = at + (k == LogicalKeyboardKey.arrowLeft ? -1 : 1);
      if (to >= 0 && to < buttons.length) buttons[to].requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      final here = buttons[at].rect;
      final up = k == LogicalKeyboardKey.arrowUp;
      final line = [
        for (final b in buttons)
          if (up
              ? b.rect.bottom <= here.top + 1
              : b.rect.top >= here.bottom - 1)
            b,
      ];
      if (line.isNotEmpty) {
        (up ? line.last : line.first).requestFocus();
      } else if (!up) {
        below?.call();
      }
      return KeyEventResult.handled;
    }
    return null;
  }

  /// [primary] is the player's or nobody's: the player itself, a node
  /// inside it, nothing, or a scope above it with no focused child.
  bool _focusIsOurs(FocusNode? primary) {
    if (primary == null || _rootFocus.hasFocus) return true;
    return primary is FocusScopeNode && _rootFocus.ancestors.contains(primary);
  }

  /// Keyboard focus is in a text field (inside the player, as a search
  /// box in a panel): its keys are text, not player shortcuts (BUG-066).
  static bool _typing() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// A click or a tap on the player takes keyboard focus back from a
  /// field beside it (the Twitch chat input), so the player's keys work
  /// again (BUG-066).
  void _onPointerDown(PointerDownEvent e) {
    _downAt = e.localPosition;
    sleepTimer.userInput();
    if (!_rootFocus.hasFocus) _rootFocus.requestFocus();
  }

  /// [dispose] of a screen that never set up playback (BUG-094).
  void _disposeUnavailable() {
    zoom.dispose();
    pinchScale.dispose();
    statsVisible.dispose();
    brightness.dispose();
    feedback.dispose();
    holding.dispose();
    barHeight.dispose();
    sheetHeight.dispose();
    _skipOfferTimer?.cancel();
    skipOffer.dispose();
    now.dispose();
    _skipFocus.dispose();
    _upNextFocus.dispose();
    _askFocus.dispose();
    if (widget.tvLayout) thread?.dispose();
    _tvActions.dispose();
    _tvEdge.dispose();
    _tvSkip.dispose();
    osd.dispose();
    _rootFocus.dispose();
    _scrubberFocus.dispose();
    _playFocus.dispose();
    super.dispose();
  }

  @override
  void dispose() {
    _qualityTimer?.cancel();
    _sourceTimer?.cancel();
    widget.loudness?.removeListener(_onLoudness);
    if (_engineUnavailable) {
      _disposeUnavailable();
      return;
    }
    _route?.removeStatusListener(_onRouteStatus);
    if (_counted) PlayerScreen._countOpen(-1);
    WidgetsBinding.instance.removeObserver(this);
    engine.state.removeListener(_onEngine);
    sleepTimer.removeListener(_onAsking);
    sleepTimer.detach(this);
    if (_ownSleepTimer) sleepTimer.dispose();
    _sessionClaim.release();
    pip.dismissals.removeListener(_onPipDismissed);
    _systemPip?.removeListener(_onSystemPip);
    pip.active.removeListener(_syncDimming);
    pip.active.removeListener(_syncFilmHaptics);
    unawaited(_filmHaptics?.dispose());
    windowFullscreen.removeListener(_onWindowFullscreen);
    unawaited(pip.configure(autoEnter: false));
    // On a Mac it ends after the window's animation, if there is one.
    final large = pip.leave();
    unawaited(pip.fullscreen(false));
    letTurn();
    osd.removeListener(_onOsd);
    upNext.removeListener(_onUpNext);
    widget.subtitleSettings?.removeListener(_onSubtitleSettings);
    widget.audioProcessing?.removeListener(_applyAudioProcessing);
    _autoSelectTimer?.cancel();
    _feedbackTimer?.cancel();
    _tapSeekTimer?.cancel();
    _clockTimer?.cancel();
    _segmentsTimer?.cancel();
    final e = engine;
    if (statsVisible.value && e is StatsEngine) {
      (e as StatsEngine).setStatsActive(false);
    }
    if (_brightnessChanged) _brightness.reset();
    zoom.dispose();
    pinchScale.dispose();
    statsVisible.dispose();
    brightness.dispose();
    feedback.dispose();
    holding.dispose();
    barHeight.dispose();
    sheetHeight.dispose();
    _skipOfferTimer?.cancel();
    skipOffer.dispose();
    now.dispose();
    _skipFocus.dispose();
    _upNextFocus.dispose();
    _askFocus.dispose();
    _progress?.close();
    request.trickplay?.dispose();
    upNext.dispose();
    if (widget.tvLayout) thread?.dispose();
    _tvActions.dispose();
    _tvEdge.dispose();
    _tvSkip.dispose();
    osd.dispose();
    _rootFocus.dispose();
    _scrubberFocus.dispose();
    _playFocus.dispose();
    unawaited(_hdr.dispose());
    engine.dispose();
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    // Not now: its listeners may not rebuild while the tree is locked.
    unawaited(
      large.then(
        (_) => _miniFromFullscreen
            ? _restoreFullscreen()
            : closeWindowFullscreen(this),
      ),
    );
    super.dispose();
  }

  // ---- actions -------------------------------------------------------------

  /// The film is paused on purpose: what opens it again by itself leaves it
  /// paused (BUG-804).
  bool _held = false;

  void _hold() {
    _held = true;
    engine.pause();
  }

  void togglePlay() {
    if (_engineUnavailable) return;
    // UI-062: play rises into a click, pause clicks and falls away.
    if (engine.state.value.playing) {
      Haptics.play(HapticEvent.pause);
      _hold();
    } else {
      Haptics.play(HapticEvent.play);
      resume();
    }
    osd.show();
  }

  /// Play (Space, the Play button, the media keys, TV OK, the lock screen).
  /// At the end of an item (BUG-020) it goes on to the next one, with or
  /// without the Up Next card, and never restarts an item that has an Up
  /// Next chain (an episode): a replay would write a position near the
  /// start over the finished episode. While the next item is loading, or
  /// after the last episode, it does nothing. Only a video without a chain
  /// (a movie, a loose file) plays again from the start.
  void resume() {
    if (_engineUnavailable) return;
    if (_brokeOff(engine.state.value)) {
      retry();
      return;
    }
    if (engine.state.value.completed) {
      if (upNext.visible) {
        upNext.playNow();
        return;
      }
      final next = _next;
      if (next != null) {
        playNext(next);
        return;
      }
      if (_loadNext != null) return;
      engine.seek(Duration.zero);
    }
    _held = false;
    engine.play();
  }

  void seekBy(Duration delta) {
    if (_engineUnavailable) return;
    final liveSeek = widget.onLiveSeek;
    if (_live && liveSeek != null) {
      if (widget.canSeek?.call() != false) liveSeek(delta);
      osd.show();
      return;
    }
    final s = engine.state.value;
    var target = s.position + delta;
    if (target < Duration.zero) target = Duration.zero;
    if (s.duration > Duration.zero && target > s.duration) target = s.duration;
    seekTo(target);
  }

  void seekTo(Duration target) {
    if (_engineUnavailable) return;
    if (widget.canSeek?.call() == false) {
      osd.show();
      return;
    }
    // BUG-317: nothing is left after the end. libmpv would forget there that
    // the item has ended, and the Up Next card would go with it.
    if (_endHandled && target >= engine.state.value.position) {
      osd.show();
      return;
    }
    // The end stopped it, not the viewer: back from there it plays on.
    final back = _endHandled && !engine.state.value.playing;
    final sought = _seekEngine(target);
    if (back) sought.then((_) => _playOn());
    osd.show();
  }

  void _playOn() {
    if (!mounted || _closing || _engineUnavailable) return;
    final s = engine.state.value;
    if (s.playing || s.completed) return;
    _held = false;
    engine.play();
  }

  /// Seeks past the skip segment at the playhead (Skip Intro).
  void skipSegment() {
    if (_engineUnavailable) return;
    final seg = skipSegmentOf(engine.state.value);
    if (seg == null) return;
    if (seg.kind == SkipKind.credits) _markWatchedFromCredits();
    seekTo(seg.end);
  }

  /// BUG-112: leaving an episode from its ending (skipping the credits, Up
  /// Next or «Следующая серия» during or after them) means it was watched,
  /// even below the watched threshold: its progress is reported as the end
  /// before it closes or seeks on.
  void _markWatchedFromCredits() {
    if (_finished || _watchedFromCredits) return;
    final s = engine.state.value;
    if (s.duration <= Duration.zero) return;
    final inCredits = request.skipSegments.any(
      (seg) =>
          seg.kind == SkipKind.credits &&
          s.position >= seg.start - const Duration(seconds: 1),
    );
    if (!inCredits && _creditsOffered == null) return;
    _watchedFromCredits = true;
    _progress?.report(position: s.duration);
  }

  /// «Пропустить эндинг» on the Up Next card: past the credits it was
  /// offered for, to what follows them (an anime's preview, a scene after
  /// the credits); the card goes.
  void skipOfferedCredits() {
    if (_engineUnavailable) return;
    final seg = _creditsOffered;
    if (seg == null) return;
    upNext.hide();
    _markWatchedFromCredits();
    seekTo(seg.end);
  }

  /// Polls [PlayRequest.refreshSkipSegments] of the current request every
  /// [PlayerScreen.skipSegmentsRefresh] (BUG-084): the season of an
  /// episode is analysed while it plays, and the first episodes of a
  /// season would never get their opening otherwise. The first round is
  /// asked in [_earlySegmentPolls] steps (BUG-339): what the chapters of a
  /// new episode say is stored within seconds, and an opening often starts
  /// at once. Stops once the
  /// segments it got stay the same for three rounds, after
  /// [_maxSegmentRefreshes], or when another item plays.
  void _watchSkipSegments() {
    _segmentsTimer?.cancel();
    _segmentsTimer = null;
    final refresh = request.refreshSkipSegments;
    if (refresh == null || widget.skipMode == SkipMode.off) return;
    var ticks = 0;
    var polls = 0;
    var same = 0;
    var busy = false;
    late final Timer timer;
    timer = Timer.periodic(widget.skipSegmentsRefresh ~/ _earlySegmentPolls, (
      _,
    ) async {
      ticks++;
      // Only these count for stopping: the chapters are there long before
      // the rest of the season is heard.
      final round = ticks % _earlySegmentPolls == 0;
      if (busy || (ticks > _earlySegmentPolls && !round)) return;
      busy = true;
      if (round) polls++;
      List<SkipSegment> found;
      try {
        found = await refresh();
      } catch (e) {
        debugPrint('PlayerScreen: skip segments not refreshed: $e');
        found = const [];
      } finally {
        busy = false;
      }
      if (!mounted || _closing || _segmentsTimer != timer) return;
      if (listEquals(found, request.skipSegments)) {
        if (round && found.isNotEmpty && ++same >= 3) timer.cancel();
      } else if (found.isNotEmpty) {
        same = 0;
        setState(() => request = request.withSkipSegments(found));
      }
      if (polls >= _maxSegmentRefreshes) timer.cancel();
    });
    _segmentsTimer = timer;
  }

  /// Previous chapter (or the start of this one after a few seconds).
  void previousChapter() {
    if (_engineUnavailable) return;
    final s = engine.state.value;
    final target = previousChapterStart(chaptersOf(s), s.position);
    if (target != null) _seekChapter(target);
  }

  void nextChapter() {
    if (_engineUnavailable) return;
    final s = engine.state.value;
    final target = nextChapterStart(chaptersOf(s), s.position);
    if (target != null) _seekChapter(target);
  }

  void _seekChapter(Duration target, {bool quiet = false}) {
    final chapters = chaptersOf(engine.state.value);
    if (quiet) {
      // A remote's ↑/↓ with the OSD hidden: the pill only.
      if (widget.canSeek?.call() == false) return;
      engine.seek(target);
      _progress?.onSeek(target);
    } else {
      seekTo(target);
    }
    final i = chapterIndexAt(chapters, target);
    if (i >= 0) {
      showFeedback(
        OsdFeedback(
          icon: Icons.bookmark_rounded,
          label: chapterTitle(chapters, i, PaPlayerStrings.of(context)),
        ),
      );
    }
  }

  void setZoom(VideoZoom z) {
    if (_engineUnavailable) return;
    zoom.value = z;
    pinchScale.value = 1.0;
    showFeedback(
      OsdFeedback(
        icon: Icons.aspect_ratio_rounded,
        label: OsdSidePanelLabels.zoom(z, PaPlayerStrings.of(context)),
      ),
    );
  }

  void cycleZoom() => setZoom(zoom.value.next);

  /// Speed one step slower / faster along [PlayerScreen.speeds].
  void stepSpeed(int direction) {
    if (_engineUnavailable) return;
    final rate = engine.state.value.rate;
    final speeds = widget.speeds;
    var i = speeds.indexWhere((r) => (r - rate).abs() < 0.001);
    if (i < 0) {
      // Between two steps: the nearest one in that direction.
      i = direction > 0
          ? speeds.lastIndexWhere((r) => r < rate)
          : speeds.indexWhere((r) => r > rate);
      if (i < 0) i = direction > 0 ? -1 : speeds.length;
    }
    final j = (i + direction).clamp(0, speeds.length - 1);
    engine.setRate(speeds[j]);
    showFeedback(
      OsdFeedback(
        icon: Icons.speed_rounded,
        label: PaPlayerStrings.of(context).times(speeds[j]),
      ),
    );
  }

  /// «Сохранить отчёт» (PLAY-010): one fresh reading of the stats, then
  /// the report files to [PlayerScreen.statsExporter].
  Future<void> exportStats() async {
    if (_engineUnavailable) return;
    final export = PlayerScreen.statsExporter;
    if (export == null) return;
    final e = engine;
    if (e is StatsEngine && !statsVisible.value) {
      await (e as StatsEngine).setStatsActive(true);
      await (e as StatsEngine).setStatsActive(false);
    }
    if (!mounted) return;
    final s = engine.state.value;
    await export(
      context,
      playbackReportFiles(
        s.playbackStats ?? const PlaybackStats(),
        extra: s.stats,
      ),
    );
  }

  void setStatsVisible(bool v) {
    if (statsVisible.value == v) return;
    statsVisible.value = v;
    final e = engine;
    if (e is StatsEngine) (e as StatsEngine).setStatsActive(v);
  }

  /// Shows [f] in the pill for a moment.
  void showFeedback(
    OsdFeedback f, {
    Duration time = const Duration(milliseconds: 900),
  }) {
    _feedbackTimer?.cancel();
    feedback.value = f;
    _feedbackTimer = Timer(time, () => feedback.value = null);
  }

  /// Changed elsewhere: the quick menu of a TV over the film.
  void _onLoudness() {
    final to = widget.loudness!.value;
    if ((to - _userVolume).abs() > .01) _loud(to);
  }

  /// While the film is quieter, the new level is the user's, and the fade
  /// goes on from it.
  void _loud(double value) => _applyVolume(value);

  void setVolume(double v) {
    if (_engineUnavailable) return;
    final value = v.clamp(0.0, 100.0);
    _loud(value);
    widget.loudness?.value = value;
    final l = PaPlayerStrings.of(context);
    showFeedback(
      OsdFeedback(
        icon: value == 0
            ? Icons.volume_off_rounded
            : value < 50
            ? Icons.volume_down_rounded
            : Icons.volume_up_rounded,
        label: '${l.volume} ${value.round()} %',
        level: value / 100,
      ),
    );
  }

  void setBrightness(double v) {
    if (_engineUnavailable) return;
    final value = v.clamp(0.0, 1.0);
    _brightnessChanged = true;
    brightness.value = value;
    _brightness.write(value);
    final l = PaPlayerStrings.of(context);
    showFeedback(
      OsdFeedback(
        icon: Icons.brightness_6_rounded,
        label: '${l.brightness} ${(value * 100).round()} %',
        level: value,
      ),
    );
  }

  /// Long press on the video: 2× until released.
  void startHold() {
    if (_engineUnavailable || osd.panel != OsdPanel.none) return;
    final s = engine.state.value;
    if (!s.playing || holding.value) return;
    _rateBeforeHold = s.rate;
    holding.value = true;
    engine.setRate(2.0);
    Haptics.play(HapticEvent.longPress);
  }

  void endHold() {
    if (_engineUnavailable) return;
    if (!holding.value) return;
    holding.value = false;
    engine.setRate(_rateBeforeHold ?? 1.0);
    _rateBeforeHold = null;
  }

  /// A double tap on a side: seek by [PlayerScreen.seekStep], adding up
  /// quick repeats in the feedback ("+30 s").
  void tapSeek(int direction) {
    if (_engineUnavailable) return;
    final step = direction < 0 ? -widget.seekStep : widget.seekStep;
    if (_tapSeekTotal != Duration.zero &&
        _tapSeekTotal.isNegative != step.isNegative) {
      _tapSeekTotal = Duration.zero;
    }
    _tapSeekTotal += step;
    _tapSeekTimer?.cancel();
    _tapSeekTimer = Timer(
      const Duration(milliseconds: 900),
      () => _tapSeekTotal = Duration.zero,
    );
    seekBy(step);
    showFeedback(
      OsdFeedback(
        icon: direction < 0
            ? Icons.fast_rewind_rounded
            : Icons.fast_forward_rounded,
        label: PaPlayerStrings.of(context).seconds(_tapSeekTotal.inSeconds),
        alignment: direction < 0
            ? const Alignment(-0.7, 0)
            : const Alignment(0.7, 0),
      ),
    );
  }

  /// The volume before [toggleMute], to come back to.
  double _unmuted = 100;

  void toggleMute() {
    final v = _userVolume;
    if (v > 0) _unmuted = v;
    setVolume(v > 0 ? 0 : _unmuted);
  }

  /// The bar's «previous»: the chapter before, or the start of the film.
  void previous() {
    if (_engineUnavailable) return;
    final s = engine.state.value;
    chaptersOf(s).length > 1 ? previousChapter() : seekTo(Duration.zero);
  }

  /// What the bar's «next» does now; null: nothing follows.
  ({String tooltip, VoidCallback run})? nextAction(BuildContext context) {
    final s = engine.state.value;
    final chapters = chaptersOf(s);
    if (nextChapterStart(chapters, s.position) != null) {
      return (
        tooltip: PlayerBarStrings.of(context).nextChapter,
        run: nextChapter,
      );
    }
    return nextTitleAction(context);
  }

  /// The episode or the title after this one, chapters aside.
  ({String tooltip, VoidCallback run})? nextTitleAction(BuildContext context) {
    final next = _next;
    if (next == null) return null;
    return (
      tooltip: next.headingIn(PaPlayerStrings.of(context)),
      run: () => playNext(next),
    );
  }

  Future<void> toggleFullscreen() async {
    if (!_isDesktop) return;
    await setWindowFullscreen(!_fullscreen, viewer: this);
  }

  /// A phone turns the film by a button too: with its rotation lock on
  /// nothing else does (BUG-729). A tablet has room as it stands and may
  /// ignore the request.
  bool _canTurn(Size size) =>
      !kIsWeb &&
      !widget.tvLayout &&
      size.shortestSide < 600 &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// The player that holds the phone turned. A new one on the same page (a
  /// quality of Twitch) takes it over before the old one is disposed.
  static PlayerScreenState? _turnedBy;

  /// On its side, or upright again.
  void turn() {
    final size = MediaQuery.sizeOf(context);
    if (!_canTurn(size)) return;
    _turnedBy = this;
    PhoneTurn.hold(
      size.width > size.height ? PhoneTurn.upright : PhoneTurn.onSide,
      size,
    );
  }

  /// The phone turns as its owner set it again: the film is over, or it goes
  /// on in a small window of the app.
  void letTurn() {
    if (!identical(_turnedBy, this)) return;
    _turnedBy = null;
    PhoneTurn.release();
  }

  void _onWindowFullscreen() {
    _syncDimming();
    if (mounted) setState(() {});
  }

  /// The other monitors are dark while the film fills this one.
  void _syncDimming() => unawaited(
    pip.fullscreen(_fullscreen && !(pip.window && pip.active.value)),
  );

  void closePanel() {
    if (_tvPanel) {
      _tvLast = switch (osd.panel) {
        OsdPanel.audio || OsdPanel.chapters => osd.panel,
        _ when osd.panel.isSettingsPage => OsdPanel.settings,
        OsdPanel.settings || OsdPanel.video => OsdPanel.settings,
        _ => widget.tvActions == null ? OsdPanel.subtitles : OsdPanel.settings,
      };
    }
    osd.closePanel();
    // A broadcast has no line of time.
    (_tvPanel && _live ? _playFocus : _scrubberFocus).requestFocus();
  }

  /// Back/Esc: back from a subtitle page to the subtitles tab, else close
  /// the panel, else leave the player's own fullscreen (desktop), else
  /// exit.
  void handleBack() {
    if (osd.panel.isSubtitlePage) {
      osd.openPanel(OsdPanel.subtitles);
      return;
    }
    if ((osd.panel.isSettingsPage && osd.fromSettings) ||
        (_tvPanel && osd.panel == OsdPanel.video)) {
      osd.openPanel(OsdPanel.settings);
      return;
    }
    if (osd.panel != OsdPanel.none) {
      closePanel();
      return;
    }
    if (pip.window && pip.active.value) {
      leaveMiniWindow();
      return;
    }
    // BUG-307: the window still moves. The first press calls the mini window
    // off, one more before it stands still closes the film.
    if (_callingOffPip) return exit();
    if (pip.window && _enteringPip) {
      _callOffPip();
      return;
    }
    if (ownsWindowFullscreen(this)) {
      toggleFullscreen();
      return;
    }
    exit();
  }

  /// «Back» of the system, a gesture or a button that is no key (Android 16):
  /// it puts away what the Back key puts away first (BUG-625).
  void _systemBack() {
    if (sleepTimer.asking) return sleepTimer.stillWatching();
    if (thread case final t? when t.open) return t.cancel();
    if (upNext.visible) return upNext.hide();
    if (playbackError != null) return exit();
    if (!osd.visible && skipOffer.value != null) return _dropSkipOffer();
    handleBack();
  }

  /// Where [retry] opens the item: kept while it does not open.
  Duration? _retryAt;

  /// Opens the current item again after a playback error (BUG-003), from
  /// where it stopped if it had played. The engine opens it there: a
  /// moment at the start would be saved as the progress (BUG-233).
  Future<void> retry() {
    _forgetSource();
    return _openAgain(play: true);
  }

  Future<void> _openAgain({bool? play}) {
    if (_engineUnavailable) return Future.value();
    final s = engine.state.value;
    if (s.duration > Duration.zero && s.position > Duration.zero) {
      _retryAt = s.position;
    }
    return _openCurrent(at: _retryAt, play: play ?? !_held);
  }

  void exit() {
    if (_engineUnavailable) {
      Navigator.maybeOf(context)?.maybePop();
      return;
    }
    if (_closing) return;
    _closing = true;
    letTurn();
    upNext.hide();
    // PLAY-022: the timer belongs to this viewing.
    sleepTimer.detach(this);
    sleepTimer.cancel();
    _setQuieter(sleep: 1);
    _progress?.report();
    final nav = Navigator.maybeOf(context);
    if (nav != null && nav.canPop()) nav.pop();
  }

  // ---- input ---------------------------------------------------------------

  bool get _seekFocus {
    final p = FocusManager.instance.primaryFocus;
    return !osd.visible || p == _rootFocus || p == _scrubberFocus;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) {
      if ((thread?.pressed ?? false) &&
          (e.logicalKey == LogicalKeyboardKey.arrowLeft ||
              e.logicalKey == LogicalKeyboardKey.arrowRight)) {
        thread!.up();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    // BUG-066: a text field's keys are text; Esc still closes and goes back.
    if (_typing() && e.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    final wasVisible = osd.visible;
    final repeat = e is KeyRepeatEvent;

    // PLAY-022: any key answers «Вы ещё смотрите?» (and does nothing
    // else); with the OSD hidden, Select takes «Продлить».
    // On a TV its two buttons are lit and pressed like all others.
    if (sleepTimer.asking) {
      if (widget.tvLayout && _askFocus.hasFocus) {
        final done = _promptKey(_askFocus, e);
        if (done != null) return done;
      }
      sleepTimer.stillWatching();
      return KeyEventResult.handled;
    }
    sleepTimer.userInput();
    // UI-081: ⌘ and a key belong to the menu bar (Mac, iPad): ⌘P is not P.
    if (_menuBarPlatform && HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (sleepTimer.warning &&
        !wasVisible &&
        (k == LogicalKeyboardKey.select ||
            k == LogicalKeyboardKey.enter ||
            k == LogicalKeyboardKey.numpadEnter ||
            k == LogicalKeyboardKey.gameButtonA)) {
      if (!repeat) sleepTimer.extend();
      return KeyEventResult.handled;
    }

    if (thread case final t? when t.open) {
      if (k == LogicalKeyboardKey.arrowLeft ||
          k == LogicalKeyboardKey.arrowRight) {
        repeat ? t.again() : t.down(k == LogicalKeyboardKey.arrowLeft ? -1 : 1);
        return KeyEventResult.handled;
      }
      final watches =
          k == LogicalKeyboardKey.select ||
          k == LogicalKeyboardKey.enter ||
          k == LogicalKeyboardKey.numpadEnter ||
          k == LogicalKeyboardKey.gameButtonA ||
          k == LogicalKeyboardKey.space ||
          k == LogicalKeyboardKey.mediaPlay ||
          k == LogicalKeyboardKey.mediaPlayPause;
      if (!repeat) watches ? t.watch() : t.cancel();
      return KeyEventResult.handled;
    }

    if (upNext.visible) {
      if (k == LogicalKeyboardKey.escape ||
          k == LogicalKeyboardKey.goBack ||
          k == LogicalKeyboardKey.browserBack ||
          // TV-002: gamepad B is Back, as on Android TV.
          k == LogicalKeyboardKey.gameButtonB) {
        if (!repeat) upNext.hide();
        return KeyEventResult.handled;
      }
      if (_tvPanel && _upNextFocus.hasFocus) {
        // DSN-068: the capsule is one button; «Up» and «Down» are for the
        // panel, the other arrows lead the film as without it.
        if (k == LogicalKeyboardKey.arrowUp ||
            k == LogicalKeyboardKey.arrowDown) {
          osd.show();
          _playFocus.requestFocus();
          return KeyEventResult.handled;
        }
        if (repeat &&
            k != LogicalKeyboardKey.arrowLeft &&
            k != LogicalKeyboardKey.arrowRight) {
          return KeyEventResult.handled;
        }
      } else if (_upNextFocus.hasFocus) {
        final done = _promptKey(
          _upNextFocus,
          e,
          below: () {
            osd.show();
            (wasVisible ? _playFocus : _scrubberFocus).requestFocus();
          },
        );
        if (done != null) return done;
      }
      // A remote that went to the controls presses what is lit there; a
      // keyboard says «next» from wherever it is.
      final lit = widget.tvLayout && wasVisible && !_rootFocus.hasPrimaryFocus;
      if (!lit &&
              (k == LogicalKeyboardKey.select ||
                  k == LogicalKeyboardKey.enter ||
                  k == LogicalKeyboardKey.numpadEnter ||
                  k == LogicalKeyboardKey.gameButtonA) ||
          k == LogicalKeyboardKey.mediaPlay ||
          k == LogicalKeyboardKey.mediaPlayPause ||
          // BUG-353: as in the media panel of the system.
          k == LogicalKeyboardKey.mediaTrackNext) {
        if (!repeat) {
          _cardKeyAt = DateTime.now();
          upNext.playNow();
        }
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.mediaTrackPrevious) {
        if (!repeat) {
          _cardKeyAt = DateTime.now();
          previous();
        }
        return KeyEventResult.handled;
      }
    }
    // BUG-003: over a playback error, Back leaves the player and the
    // other keys move between and press its buttons.
    if (playbackError != null) {
      if (k == LogicalKeyboardKey.escape ||
          k == LogicalKeyboardKey.goBack ||
          k == LogicalKeyboardKey.browserBack ||
          // TV-002: gamepad B is Back, as on Android TV.
          k == LogicalKeyboardKey.gameButtonB) {
        if (!repeat) exit();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (k == LogicalKeyboardKey.escape ||
        k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.browserBack ||
        // TV-002: gamepad B is Back, as on Android TV.
        k == LogicalKeyboardKey.gameButtonB) {
      // «Back» puts away the offer alone.
      if (!wasVisible && skipOffer.value != null) {
        if (!repeat) _dropSkipOffer();
        return KeyEventResult.handled;
      }
      if (!repeat) handleBack();
      return KeyEventResult.handled;
    }
    if (osd.panel != OsdPanel.none) {
      // BUG-150: the key that opens «Information» closes it too.
      if (osd.panel == OsdPanel.info &&
          (k == LogicalKeyboardKey.keyI || k == LogicalKeyboardKey.info)) {
        if (!repeat) closePanel();
        return KeyEventResult.handled;
      }
      osd.show();
      return KeyEventResult.ignored; // let the panel traverse/activate
    }
    if (k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.mediaPlayPause ||
        k == LogicalKeyboardKey.mediaPlay ||
        k == LogicalKeyboardKey.mediaPause) {
      if (repeat) return KeyEventResult.handled;
      if (k == LogicalKeyboardKey.mediaPlay) {
        resume();
      } else if (k == LogicalKeyboardKey.mediaPause) {
        _hold();
      } else {
        togglePlay();
      }
      osd.show();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA) {
      // With the OSD hidden, Select takes the Skip Intro offer.
      if (!wasVisible &&
          (_tvPanel ? skipOffer.value : skipSegmentOf(engine.state.value)) !=
              null) {
        if (!repeat) skipSegment();
        return KeyEventResult.handled;
      }
      if (_seekFocus) {
        if (!repeat) togglePlay();
        return KeyEventResult.handled;
      }
      osd.show();
      return KeyEventResult.ignored; // activates the focused button
    }
    if (_live &&
        widget.onGoLive != null &&
        (k == LogicalKeyboardKey.end ||
            k == LogicalKeyboardKey.mediaTrackNext)) {
      if (!repeat) widget.onGoLive!();
      osd.show();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.pageUp ||
        k == LogicalKeyboardKey.mediaTrackPrevious) {
      if (!repeat) previousChapter();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.pageDown ||
        k == LogicalKeyboardKey.mediaTrackNext) {
      if (!repeat) nextChapter();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaFastForward ||
        k == LogicalKeyboardKey.mediaSkipForward) {
      seekBy(widget.seekStep);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.mediaRewind ||
        k == LogicalKeyboardKey.mediaSkipBackward) {
      seekBy(-widget.seekStep);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.arrowRight) {
      if (_seekFocus && _live && widget.onLiveSeek != null) {
        // Live DVR: a press is ±seekStep, a held key ±30 s every 0.3 s.
        final now = DateTime.now();
        if (repeat &&
            _lastLiveRepeat != null &&
            now.difference(_lastLiveRepeat!) <
                const Duration(milliseconds: 300)) {
          return KeyEventResult.handled;
        }
        _lastLiveRepeat = repeat ? now : null;
        final step = repeat ? const Duration(seconds: 30) : widget.seekStep;
        seekBy(k == LogicalKeyboardKey.arrowLeft ? -step : step);
        return KeyEventResult.handled;
      }
      // On a TV nothing but the thread comes up; the line of the bar in the
      // focus moves by itself.
      if (thread case final t?
          when !_live &&
              (!wasVisible ||
                  FocusManager.instance.primaryFocus == _rootFocus)) {
        t.chapters = chaptersOf(engine.state.value);
        repeat ? t.again() : t.down(k == LogicalKeyboardKey.arrowLeft ? -1 : 1);
        return KeyEventResult.handled;
      }
      if (_seekFocus) {
        seekBy(
          k == LogicalKeyboardKey.arrowLeft
              ? -widget.seekStep
              : widget.seekStep,
        );
        return KeyEventResult.handled;
      }
      osd.show();
      // The line of time lies beside the ring too: not there.
      final p = FocusManager.instance.primaryFocus;
      if (_tvPanel && osd.panel == OsdPanel.none) {
        final right = k == LogicalKeyboardKey.arrowRight;
        // A broadcast may have nothing but the ring.
        final edge = _tvEdge.context == null ? _playFocus : _tvEdge;
        if (right && p == edge) {
          _tvFirst.requestFocus();
          return KeyEventResult.handled;
        }
        if (!right && p == _tvFirst) {
          edge.requestFocus();
          return KeyEventResult.handled;
        }
      }
      return KeyEventResult.ignored; // move between OSD buttons
    }
    if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      if (widget.arrowChapters &&
          !wasVisible &&
          chaptersOf(engine.state.value).length > 1) {
        if (!repeat) {
          final s = engine.state.value;
          final target = k == LogicalKeyboardKey.arrowUp
              ? previousChapterStart(chaptersOf(s), s.position)
              : nextChapterStart(chaptersOf(s), s.position);
          if (target != null) _seekChapter(target, quiet: true);
        }
        return KeyEventResult.handled;
      }
      final p = FocusManager.instance.primaryFocus;
      final down = widget.onArrowDown;
      if (down != null &&
          k == LogicalKeyboardKey.arrowDown &&
          (!wasVisible || p == _scrubberFocus)) {
        if (!repeat) down();
        return KeyEventResult.handled;
      }
      osd.show();
      if (_tvPanel && _live && wasVisible && p != _rootFocus && p != null) {
        // Between the buttons and what stands on the line of a broadcast;
        // below it is what the app shows with «down».
        final way = k == LogicalKeyboardKey.arrowDown
            ? TraversalDirection.down
            : TraversalDirection.up;
        if (!p.focusInDirection(way) &&
            way == TraversalDirection.down &&
            !repeat) {
          down?.call();
        }
        return KeyEventResult.handled;
      }
      if (_tvPanel && k == LogicalKeyboardKey.arrowDown) {
        // Down from the line, or with nothing over the film: what to choose.
        if (!wasVisible || p == _scrubberFocus) {
          if (!repeat) osd.openPanel(_tvLast);
          return KeyEventResult.handled;
        }
      }
      if (!wasVisible) {
        (_tvPanel ? _playFocus : _scrubberFocus).requestFocus();
        return KeyEventResult.handled;
      }
      // The Up Next card stands above the buttons.
      if (k == LogicalKeyboardKey.arrowUp &&
          p != _scrubberFocus &&
          p != _rootFocus &&
          _focusCard()) {
        return KeyEventResult.handled;
      }
      // DSN-047: the buttons stand above the timeline.
      if (k == LogicalKeyboardKey.arrowUp &&
          (p == _scrubberFocus || p == _rootFocus)) {
        _playFocus.requestFocus();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowDown && p != _scrubberFocus) {
        _scrubberFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.handled;
    }
    // As on video sites: J and L jump, K pauses.
    if (k == LogicalKeyboardKey.keyJ || k == LogicalKeyboardKey.keyL) {
      seekBy(k == LogicalKeyboardKey.keyJ ? -widget.seekStep : widget.seekStep);
      return KeyEventResult.handled;
    }
    if (repeat) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.keyK) {
      togglePlay();
      osd.show();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyP && pipSupported && _isDesktop) {
      pip.active.value ? leaveMiniWindow() : enterPip();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyF) {
      if (pip.window && pip.active.value) {
        leaveMiniWindow().then((_) {
          if (mounted && !_fullscreen) toggleFullscreen();
        });
        return KeyEventResult.handled;
      }
      toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyI || k == LogicalKeyboardKey.info) {
      osd.openPanel(osd.panel == OsdPanel.info ? OsdPanel.none : OsdPanel.info);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyM) {
      toggleMute();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyZ) {
      cycleZoom();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyS) {
      setStatsVisible(!statsVisible.value);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyC) {
      if (chaptersOf(engine.state.value).isNotEmpty) {
        osd.openPanel(OsdPanel.chapters);
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.bracketLeft ||
        k == LogicalKeyboardKey.bracketRight) {
      stepSpeed(k == LogicalKeyboardKey.bracketLeft ? -1 : 1);
      return KeyEventResult.handled;
    }
    osd.show();
    return KeyEventResult.ignored;
  }

  // ---- build ---------------------------------------------------------------

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_engineUnavailable) return;
    // UI-021: with TalkBack, VoiceOver, Narrator or Orca on, the OSD stays.
    osd.holdVisible = MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
    // An unfolded phone has no button to turn back.
    final size = MediaQuery.maybeSizeOf(context);
    if (size != null && !_canTurn(size)) letTurn();
    // BUG-016: the player counts as open once its route has come in, so
    // the app's banners leave after the transition, not during it.
    if (!_counted && _route == null) {
      final animation = ModalRoute.of(context)?.animation;
      if (animation == null || animation.isCompleted) {
        _counted = true;
        PlayerScreen._countOpen(1);
      } else {
        _route = animation..addStatusListener(_onRouteStatus);
      }
    }
  }

  /// The entrance animation of the player's route, while it runs.
  Animation<double>? _route;

  /// This player is in [PlayerScreen.anyOpen].
  bool _counted = false;

  void _onRouteStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || _counted) return;
    _route?.removeStatusListener(_onRouteStatus);
    _counted = true;
    PlayerScreen._countOpen(1);
  }

  @override
  Widget build(BuildContext context) {
    if (_engineUnavailable) {
      return PlayerUnavailableView(
        title: widget.request.title,
        onBack: () => Navigator.of(context).maybePop(),
      );
    }
    // DSN-030: the player is always dark, so its glass is the dark glass of
    // the palette even under a light app; blur and transparency settings
    // come from the app's PaGlassSettings.
    final glass = PaGlassSettings.maybeOf(context);
    final window = MediaQuery.sizeOf(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _systemBack();
      },
      child: PaGlassSettings(
        scheme: PaTokens.glassScheme,
        performance: glass?.performance ?? PaPerformanceProfile.full,
        reduceTransparency: glass?.reduceTransparency ?? false,
        child: Theme(
          data: PaTokens.theme,
          child: PlayerFocusLook(
            always: widget.tvLayout,
            child: Focus(
              focusNode: _rootFocus,
              autofocus: true,
              onKeyEvent: _onKey,
              child: Scaffold(
                backgroundColor: const Color(0xFF000000),
                body: Listener(
                  // PLAY-022: a click or a tap counts as someone watching.
                  // BUG-066: and takes focus back to the player.
                  onPointerDown: _onPointerDown,
                  // BUG-085: the mouse cursor hides with the OSD and comes back
                  // with it when the mouse moves.
                  child: ListenableBuilder(
                    listenable: osd,
                    builder: (context, child) => MouseRegion(
                      key: const ValueKey('player-cursor'),
                      onHover: (_) => osd.show(),
                      cursor: osd.visible
                          ? SystemMouseCursors.basic
                          : SystemMouseCursors.none,
                      child: child,
                    ),
                    child: ValueListenableBuilder<bool>(
                      valueListenable: pip.active,
                      builder: (context, inPip, _) => Stack(
                        fit: StackFit.expand,
                        children: [
                          Semantics(
                            // A mini window has no bar to show (BUG-356).
                            label: inPip && pip.window
                                ? null
                                : PaPlayerStrings.of(context).toggleControls,
                            onTap: inPip && pip.window ? null : _onVideoTap,
                            child: GestureDetector(
                              key: const ValueKey('osd-video'),
                              excludeFromSemantics: true,
                              behavior: HitTestBehavior.opaque,
                              onTap: _onVideoTap,
                              onDoubleTapDown: (d) {
                                _doubleTapAt = d.localPosition;
                                _doubleTapKind = d.kind;
                              },
                              onDoubleTap: _onDoubleTap,
                              onLongPressStart: (_) => startHold(),
                              onLongPressEnd: (_) => endHold(),
                              onLongPressCancel: endHold,
                              onScaleStart: _onScaleStart,
                              onScaleUpdate: _onScaleUpdate,
                              onScaleEnd: _onScaleEnd,
                              // UI-080: on a half-open iPhone Duo the
                              // picture is above the fold (left of it), the
                              // controls are below (right).
                              child: PaFoldPane(
                                side: PaFoldSide.first,
                                child: _ZoomedVideo(state: this),
                              ),
                            ),
                          ),
                          _DimLayer(state: this),
                          PaFoldPane(
                            side: PaFoldSide.first,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                ValueListenableBuilder<EngineState>(
                                  valueListenable: engine.state,
                                  builder: (context, s, _) => _AboveBar(
                                    state: this,
                                    window: window,
                                    enabled: !inPip,
                                    builder: (clear) => SubtitleOverlay(
                                      // Styled ASS and bitmaps are in the video
                                      // (PLAY-006).
                                      lines:
                                          s.subtitleTrack?.isOff == true ||
                                              s.subtitleRenderer ==
                                                  SubtitleRenderer.engine
                                          ? const []
                                          : s.subtitleLines,
                                      appearance: subtitleAppearance,
                                      clearBottom: clear,
                                    ),
                                  ),
                                ),
                                _BufferingIndicator(
                                  engine: engine,
                                  tv: _tvPanel,
                                  uri: request.uri,
                                ),
                                // In a PiP window: the picture and subtitles only.
                                if (!inPip || pip.overApp) ...[
                                  OsdFeedbackPill(feedback: feedback),
                                  HoldSpeedBadge(holding: holding),
                                ],
                              ],
                            ),
                          ),
                          if (!inPip || pip.overApp)
                            PaFoldPane(
                              side: PaFoldSide.second,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  // DSN-054: nothing of the controls stands under
                                  // the words about a file that does not play.
                                  _WhenFailed(
                                    state: this,
                                    builder: (context, failed) =>
                                        ListenableBuilder(
                                          listenable: Listenable.merge([
                                            osd,
                                            statsVisible,
                                          ]),
                                          builder: (context, _) => _Osd(
                                            state: this,
                                            visible: osd.visible && !failed,
                                            panel: failed
                                                ? OsdPanel.none
                                                : osd.panel,
                                            statsOn: statsVisible.value,
                                          ),
                                        ),
                                  ),
                                  if (thread case final t?)
                                    TvThreadLayer(
                                      thread: t,
                                      trickplay: request.trickplay,
                                      chapterName: (i) => chapterTitle(
                                        t.chapters,
                                        i,
                                        PaPlayerStrings.of(context),
                                      ),
                                    ),
                                  _SkipButtonLayer(state: this),
                                  ListenableBuilder(
                                    listenable: Listenable.merge([
                                      upNext,
                                      barHeight,
                                      osd,
                                      sleepTimer,
                                    ]),
                                    builder: (context, _) => upNext.visible
                                        ? _UpNextCard(state: this)
                                        : const SizedBox.shrink(),
                                  ),
                                  _SleepTimerLayer(state: this),
                                  _PlaybackErrorLayer(state: this),
                                ],
                              ),
                            )
                          else if (pip.window)
                            _MiniWindowControls(state: this),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Beside an open panel a tap closes it, as beside any sheet.
  void _onVideoTap() =>
      osd.panel != OsdPanel.none ? closePanel() : osd.toggle();

  /// A finger on a side of the picture seeks; a mouse on a computer switches
  /// full screen wherever it stands (BUG-290). The place of the click is not
  /// even known for sure there: after the switch the window changed under a
  /// still pointer, and the next click may carry the old coordinates.
  void _onDoubleTap() {
    if (osd.panel != OsdPanel.none) return closePanel();
    if (_isDesktop && _doubleTapKind == PointerDeviceKind.mouse) {
      toggleFullscreen();
      return;
    }
    final at = _doubleTapAt;
    final size = MediaQuery.sizeOf(context);
    final w = size.width;
    if (at == null || w <= 0) return;
    if (at.dx < w / 3) {
      tapSeek(-1);
    } else if (at.dx > w * 2 / 3) {
      tapSeek(1);
    } else if (_canTurn(size)) {
      turn();
    } else {
      toggleFullscreen();
    }
  }

  // ---- touch gestures: swipe (brightness / volume), pinch (zoom) ----------

  /// The finger came down where the system's own swipes begin (Control
  /// Center): what it does there is not for the film (BUG-729).
  bool _fromEdge() {
    final at = _downAt;
    if (at == null) return false;
    final edge = MediaQuery.systemGestureInsetsOf(context);
    final height = MediaQuery.sizeOf(context).height;
    return at.dy < math.max(44, edge.top) ||
        at.dy > height - math.max(44, edge.bottom);
  }

  void _onScaleStart(ScaleStartDetails d) {
    if (osd.panel != OsdPanel.none) {
      _gesture = _Gesture.none;
      return;
    }
    if (d.pointerCount >= 2 || d.kind == PointerDeviceKind.trackpad) {
      _gesture = _Gesture.pinch;
      _gestureFrom = pinchScale.value;
      return;
    }
    // A mouse drag on the desktop is not a swipe.
    if (d.kind != PointerDeviceKind.touch &&
        d.kind != PointerDeviceKind.stylus) {
      _gesture = _Gesture.none;
      return;
    }
    if (_fromEdge()) {
      _gesture = _Gesture.none;
      return;
    }
    _gesture = _Gesture.pending;
    _gestureStart = d.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final size = MediaQuery.sizeOf(context);
    switch (_gesture) {
      case _Gesture.none:
        return;
      case _Gesture.pinch:
        pinchScale.value = clampPinchScale(_gestureFrom * d.scale);
        showFeedback(
          OsdFeedback(
            icon: Icons.zoom_in_rounded,
            label: PaPlayerStrings.of(context)
                .times((pinchScale.value * 10).round() / 10),
          ),
        );
        return;
      case _Gesture.pending:
        if (d.pointerCount >= 2) {
          _gesture = _Gesture.pinch;
          _gestureFrom = pinchScale.value / (d.scale <= 0 ? 1 : d.scale);
          return;
        }
        final delta = d.localFocalPoint - _gestureStart;
        if (delta.distance < 16) return;
        // Mostly horizontal: not a level swipe.
        if (delta.dy.abs() < delta.dx.abs() * 1.5) {
          _gesture = _Gesture.none;
          return;
        }
        if (_gestureStart.dx < size.width / 2) {
          _gesture = _Gesture.brightness;
          _gestureFrom = brightness.value;
        } else {
          _gesture = _Gesture.volume;
          _gestureFrom = _userVolume / 100;
        }
        _gestureStart = d.localFocalPoint;
        return;
      case _Gesture.brightness:
      case _Gesture.volume:
        // A swipe over 70 % of the height goes from 0 to 100 %.
        final travel = math.max(1.0, size.height * 0.7);
        final v =
            _gestureFrom - (d.localFocalPoint.dy - _gestureStart.dy) / travel;
        _gesture == _Gesture.brightness ? setBrightness(v) : setVolume(v * 100);
        return;
    }
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_gesture == _Gesture.pinch && pinchScale.value < 1.05) {
      pinchScale.value = 1.0;
    }
    _gesture = _Gesture.none;
  }
}

enum _Gesture { none, pending, brightness, volume, pinch }

/// The video surface in the zoom mode and pinch scale. The tree keeps one
/// shape in every mode, so the engine's surface is never rebuilt.
class _ZoomedVideo extends StatelessWidget {
  const _ZoomedVideo({required this.state});
  final PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([state.zoom, state.pinchScale]),
      builder: (context, _) {
        final z = state.zoom.value;
        return ClipRect(
          child: Transform.scale(
            key: const ValueKey('osd-video-scale'),
            scale: state.pinchScale.value,
            child: LayoutBuilder(
              builder: (context, c) {
                var w = c.maxWidth;
                var h = c.maxHeight;
                final aspect = z.aspect;
                if (aspect != null && w.isFinite && h.isFinite && h > 0) {
                  if (w / h > aspect) {
                    w = h * aspect;
                  } else {
                    h = w / aspect;
                  }
                }
                return Center(
                  child: SizedBox(
                    key: const ValueKey('osd-video-box'),
                    width: w,
                    height: h,
                    child: state.engine.buildVideo(context, fit: z.boxFit),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// The dimming layer of the brightness swipe where the platform has no
/// window brightness.
class _DimLayer extends StatelessWidget {
  const _DimLayer({required this.state});
  final PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    if (!state._brightness.dimsPicture) return const SizedBox.shrink();
    return IgnorePointer(
      child: ValueListenableBuilder<double>(
        valueListenable: state.brightness,
        builder: (context, b, _) => b >= 0.999
            ? const SizedBox.shrink()
            : ColoredBox(
                key: const ValueKey('osd-dim'),
                color: Color.fromRGBO(0, 0, 0, (1 - b) * 0.85),
              ),
      ),
    );
  }
}

/// The height the visible bar covers at the bottom, for the subtitles
/// (BUG-288): on pause the bar stays, and the line must stay readable.
class _AboveBar extends StatelessWidget {
  const _AboveBar({
    required this.state,
    required this.window,
    required this.enabled,
    required this.builder,
  });

  final PlayerScreenState state;

  /// The size of the player's window. The pane of the picture is smaller when
  /// the bar is on the other side of a fold and covers nothing (UI-080).
  final Size window;
  final bool enabled;
  final Widget Function(double clear) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      state.osd,
      state.barHeight,
      state.sheetHeight,
      ?state.thread,
    ]),
    builder: (context, _) {
      final thread = state.thread;
      final line = thread == null || !enabled
          ? 0.0
          : TvThreadLayer.heightOf(
              thread.phase,
              pictures: state.request.trickplay != null,
            );
      final bar = MediaQuery.sizeOf(context) == window
          ? state.coveredHeight
          : null;
      return TweenAnimationBuilder<double>(
        tween: Tween(
          end: math.max(
            line,
            enabled && state.osd.visible && bar != null ? bar + 8 : 0,
          ),
        ),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        builder: (context, clear, _) => builder(clear),
      );
    },
  );
}

/// The Skip Intro / Credits button while the playhead is in a segment.
class _SkipButtonLayer extends StatelessWidget {
  const _SkipButtonLayer({required this.state});
  final PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    if (state.request.skipSegments.isEmpty ||
        state.widget.skipMode == SkipMode.off) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        state.engine.state,
        state.osd,
        state.upNext,
        state.barHeight,
        state.sleepTimer,
        state.skipOffer,
        ?state.widget.gamepad,
      ]),
      builder: (context, _) {
        final tv = state._tvPanel;
        final seg = tv
            // The panel has «Skip» of its own.
            ? (state.osd.visible ? null : state.skipOffer.value)
            : state.skipSegmentOf(state.engine.state.value);
        // The Up Next card replaces "Skip Credits"; one question at a time,
        // and none beside an error.
        if (seg == null ||
            state.upNext.visible ||
            state.sleepTimer.asking ||
            state._promptsWait ||
            // «OK» puts the sleep off first.
            (tv && state.sleepTimer.warning) ||
            state.playbackError != null) {
          return const SizedBox.shrink();
        }
        return _PromptPlace(
          state: state,
          child: SkipPrompt(
            key: const ValueKey('osd-skip-segment'),
            label: skipLabel(
              seg.kind,
              PaPlayerStrings.of(context),
              anime: seg.anime,
            ),
            countdown: state.autoSkipCountdown(seg, state.engine.state.value),
            total: state.widget.autoSkipDelay.inSeconds,
            onSkip: state.skipSegment,
            focusNode: state._skipFocus,
            lit: tv,
            gamepad: state.widget.gamepad?.value ?? false,
            okRight: state.widget.gamepadOkRight,
          ),
        );
      },
    );
  }
}

/// Where the prompts stand: at the end of the screen, above the controls
/// while these are shown, low in the corner otherwise.
class _PromptPlace extends StatelessWidget {
  const _PromptPlace({
    required this.state,
    this.stays = false,
    required this.child,
  });

  final PlayerScreenState state;

  /// Above the bar also while the bar is hidden: the mouse on its way to the
  /// prompt brings the bar, and the prompt must not jump from under it.
  final bool stays;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final compact = _isCompactOsd(MediaQuery.sizeOf(context).width);
    return ListenableBuilder(
      listenable: Listenable.merge([
        state.osd,
        state.barHeight,
        state.sheetHeight,
      ]),
      builder: (context, _) {
        final up = state.osd.visible || stays;
        final bar = state.coveredHeight ?? (compact ? 168.0 : 132.0);
        return SafeArea(
          child: AnimatedPadding(
            duration: PaMotion.of(context).duration(PaTokens.osdFade),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.fromLTRB(
              16,
              // The title of the film stays free.
              up ? 84 : 16,
              compact ? 16 : 40,
              up ? bar + 14 : 36,
            ),
            child: Align(alignment: Alignment.bottomRight, child: child),
          ),
        );
      },
    );
  }
}

/// Rebuilds when a file stops playing for good, or plays after all; not with
/// every step of the time.
class _WhenFailed extends StatefulWidget {
  const _WhenFailed({required this.state, required this.builder});

  final PlayerScreenState state;
  final Widget Function(BuildContext context, bool failed) builder;

  @override
  State<_WhenFailed> createState() => _WhenFailedState();
}

class _WhenFailedState extends State<_WhenFailed> {
  late final _engine = widget.state.engine.state;
  late bool _failed = widget.state.playbackError != null;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_changed);
  }

  @override
  void dispose() {
    _engine.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final failed = widget.state.playbackError != null;
    if (failed != _failed && mounted) setState(() => _failed = failed);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _failed);
}

/// Phones upright: the skip button and the Up Next card stand closer to the
/// edges, above the smaller bar.
bool _isCompactOsd(double width) => width < 600;

/// The Up Next card, bottom right above the OSD bar.
class _UpNextCard extends StatelessWidget {
  const _UpNextCard({required this.state});
  final PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    final controller = state.upNext;
    final item = controller.item;
    // BUG-084: offered in the credits (an anime's ending) — «Следующая
    // серия», and «Пропустить эндинг» when something follows them.
    final credits = state.creditsOffered;
    final duration = state.engine.state.value.duration;
    final afterCredits =
        credits != null &&
        duration > Duration.zero &&
        duration - credits.end > const Duration(seconds: 5);
    if (item == null) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final counts = controller.phase == UpNextPhase.countdown;
    final seconds = (controller.remaining.inMilliseconds / 1000).ceil();
    // A phone on its side and a TV have width, not height.
    final wide = size.height < 640 && size.width >= 600;
    final picture = item.picture;
    // The ring runs full while the seconds run out.
    final progress = counts && controller.countdown > Duration.zero
        ? 1 -
              controller.remaining.inMilliseconds /
                  controller.countdown.inMilliseconds
        : null;
    if (state._cardWaits) return const SizedBox.shrink();
    if (state._tvPanel) {
      // One layer at a time (DSN-068): the panel covers its place.
      if (state.osd.panel != OsdPanel.none) return const SizedBox.shrink();
      final heading = item.headingIn(l);
      final title = item.franchiseTitle ?? item.request.title;
      return _PromptPlace(
        state: state,
        child: SizedBox(
          key: const ValueKey('up-next'),
          width: 280,
          child: Focus(
            focusNode: state._upNextFocus,
            child: TvNextCapsule(
              key: const ValueKey('up-next-play'),
              heading: heading,
              title: title,
              said: [
                heading,
                title,
                if (counts) l.upNextIn(seconds),
              ].join('. '),
              picture: picture == null ? null : Builder(builder: picture),
              progress: progress,
              onPressed: controller.playNow,
            ),
          ),
        ),
      );
    }
    return _PromptPlace(
      state: state,
      // A TV has no pointer on its way to it.
      stays: !state.widget.tvLayout,
      child: SizedBox(
        key: const ValueKey('up-next'),
        width: math.min(
          size.width - 32,
          wide && picture != null ? 560.0 : 360.0,
        ),
        child: Focus(
          focusNode: state._upNextFocus,
          child: NextPrompt(
            heading: item.franchise ? l.upNextFranchise : l.upNext,
            title: item.franchiseTitle ?? item.request.title,
            // Another title of the franchise: which part of it starts.
            episode: item.franchise && item.franchiseTitle != item.request.title
                ? item.request.title
                : null,
            countdown: counts ? l.upNextIn(seconds) : null,
            picture: picture == null ? null : Builder(builder: picture),
            wide: wide,
            play: PromptButton(
              key: const ValueKey('up-next-play'),
              primary: true,
              // A remote sees where it is; an open panel keeps it.
              takesFocus:
                  state.widget.tvLayout && state.osd.panel == OsdPanel.none,
              icon: Icons.play_arrow_rounded,
              label: credits == null || item.franchise || !item.episode
                  ? l.playNow
                  : l.nextEpisode,
              progress: progress,
              onPressed: controller.playNow,
            ),
            others: [
              if (afterCredits)
                PromptButton(
                  key: const ValueKey('up-next-skip-credits'),
                  label: skipLabel(SkipKind.credits, l, anime: credits.anime),
                  onPressed: state.skipOfferedCredits,
                ),
              PromptButton(
                key: const ValueKey('up-next-cancel'),
                label: l.cancel,
                onPressed: controller.hide,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// PLAY-022: «Пауза через 30 с — Продлить» at the top, «Вы ещё смотрите?»
/// in the middle.
class _SleepTimerLayer extends StatelessWidget {
  const _SleepTimerLayer({required this.state});
  final PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    final sleep = state.sleepTimer;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          left: 16,
          right: 16,
          top: 84,
          child: SafeArea(
            bottom: false,
            child: Center(child: SleepTimerWarning(controller: sleep)),
          ),
        ),
        Center(
          child: Focus(
            focusNode: state._askFocus,
            child: StillWatchingPrompt(
              controller: sleep,
              takesFocus: state.widget.tvLayout,
              onPause: state.stillWatchingPause,
            ),
          ),
        ),
      ],
    );
  }
}

/// A failure that stops playback (BUG-003, UI-044): a human title and
/// hint by the stable code, the code itself small below, and two actions:
/// try again and back.
class _PlaybackErrorLayer extends StatelessWidget {
  const _PlaybackErrorLayer({required this.state});
  final PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<EngineState>(
      valueListenable: state.engine.state,
      builder: (context, s, _) {
        final error = state.playbackError;
        if (error == null) return const SizedBox.shrink();
        final l = PaPlayerStrings.of(context);
        return ColoredBox(
          key: const ValueKey('player-error'),
          color: PaTokens.videoBlack.withValues(
            // The last frame stays in sight on a TV (DSN-068).
            alpha: state._tvPanel ? .7 : .86,
          ),
          child: SafeArea(
            child: PlayerMessage(
              icon: Icons.priority_high_rounded,
              title: l.playbackErrorTitle(error.code),
              hint:
                  error.code == PlaybackErrorCode.openFailed &&
                      serverHidesName(state.request.uri)
                  ? l.errorHiddenNameHint
                  : l.playbackErrorHint(error.code),
              actions: [
                PromptButton(
                  key: const ValueKey('player-error-retry'),
                  primary: true,
                  icon: Icons.refresh_rounded,
                  takesFocus: true,
                  label: l.retry,
                  onPressed: state.retry,
                ),
                PromptButton(
                  key: const ValueKey('player-error-back'),
                  label: l.back,
                  onPressed: state.exit,
                ),
              ],
              // UI-044: the code and mpv's message only under
              // «Подробнее» (and in the report).
              below: _ErrorDetails(
                label: l.errorDetails,
                details: [
                  '${l.errorCode}: ${error.code.code}',
                  if (error.detail.isNotEmpty) error.detail,
                ].join('\n'),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// «Подробнее» under a playback error: folded until asked for.
class _ErrorDetails extends StatefulWidget {
  const _ErrorDetails({required this.label, required this.details});

  final String label;
  final String details;

  @override
  State<_ErrorDetails> createState() => _ErrorDetailsState();
}

class _ErrorDetailsState extends State<_ErrorDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: PaTokens.textSecondary);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          key: const ValueKey('player-error-details'),
          onPressed: () => setState(() => _open = !_open),
          icon: Icon(
            _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
            color: PaTokens.textSecondary,
          ),
          label: Text(widget.label, style: style),
        ),
        if (_open)
          SelectableText(
            widget.details,
            key: const ValueKey('player-error-details-text'),
            textAlign: TextAlign.center,
            style: style,
          ),
      ],
    );
  }
}

class _BufferingIndicator extends StatefulWidget {
  const _BufferingIndicator({required this.engine, this.tv = false, this.uri});
  final PlayerEngine engine;
  final bool tv;

  /// What plays, to say what it waits for.
  final String? uri;

  /// A wait this long is told in words.
  static const long = Duration(seconds: 5);

  @override
  State<_BufferingIndicator> createState() => _BufferingIndicatorState();
}

class _BufferingIndicatorState extends State<_BufferingIndicator> {
  Timer? _timer;
  bool _long = false;

  bool get _waits {
    final s = widget.engine.state.value;
    return s.buffering && s.error == null;
  }

  @override
  void initState() {
    super.initState();
    widget.engine.state.addListener(_look);
    _look();
  }

  @override
  void didUpdateWidget(_BufferingIndicator old) {
    super.didUpdateWidget(old);
    if (identical(old.engine, widget.engine)) return;
    old.engine.state.removeListener(_look);
    widget.engine.state.addListener(_look);
    _look();
  }

  @override
  void dispose() {
    widget.engine.state.removeListener(_look);
    _timer?.cancel();
    super.dispose();
  }

  void _look() {
    if (!_waits) {
      _timer?.cancel();
      _timer = null;
      _long = false;
    } else {
      _timer ??= Timer(_BufferingIndicator.long, () {
        if (mounted) setState(() => _long = true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final uri = widget.uri;
    final word = uri != null && localFolderOf(uri) == null
        ? PlayerBarStrings.of(context).waitingForNetwork
        : null;
    return IgnorePointer(
      child: ValueListenableBuilder<EngineState>(
        valueListenable: widget.engine.state,
        // Nothing loads any more behind the error screen (BUG-316).
        builder: (context, s, _) => !s.buffering || s.error != null
            ? const SizedBox.shrink()
            : widget.tv
            ? TvWaiting(word: word)
            : Stack(
                alignment: Alignment.center,
                children: [
                  const SizedBox(
                    width: 56,
                    height: 56,
                    // DSN-053: the ring of the play button, turning.
                    child: PaMoonRing(busy: true, scale: 1.3),
                  ),
                  // BUG-722: a slow network, not a broken film. Under the
                  // ring, which stays where it was.
                  if (_long && word != null)
                    Transform.translate(
                      offset: const Offset(0, 60),
                      child: Text(
                        word,
                        key: const ValueKey('player-waiting-network'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: PaTokens.text,
                          fontSize: 15,
                          shadows: const [Shadow(blurRadius: 8)],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

class _Osd extends StatelessWidget {
  const _Osd({
    required this.state,
    required this.visible,
    required this.panel,
    required this.statsOn,
  });

  final PlayerScreenState state;
  final bool visible;
  final OsdPanel panel;

  /// The live statistics are shown.
  final bool statsOn;

  @override
  Widget build(BuildContext context) {
    final engine = state.engine;
    final req = state.request;
    final l = PaPlayerStrings.of(context);
    final size = MediaQuery.sizeOf(context);
    final layout = PlayerBarLayout.of(
      size,
      tv: state.widget.tvLayout,
      desktop: state._isDesktop,
    );
    final compact = layout == PlayerBarLayout.phone;
    final placement = state.panelPlacement(size);
    // Reduce Motion: no slide, an instant fade (design 01 §4.7).
    final still = MediaQuery.of(context).disableAnimations;
    final fade = still ? Duration.zero : PaTokens.osdFade;
    double ease(double t) => t * t * t * (t * (t * 6 - 15) + 10);
    Widget shade({required bool top, required double height}) => Positioned(
      left: 0,
      right: 0,
      top: top ? 0 : null,
      bottom: top ? null : 0,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: top ? Alignment.topCenter : Alignment.bottomCenter,
            end: top ? Alignment.bottomCenter : Alignment.topCenter,
            // DSN-030: a calm veil of the palette's deepest tone
            // (`bg.sunken`) behind the title and the timeline. A long curve
            // without a corner at either end: no line where it stops.
            colors: [
              for (var i = 0; i <= 12; i++)
                PaTokens.sunken.withValues(alpha: .84 * ease(1 - i / 12)),
            ],
          ),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        // DSN-053: the film lights the bands above and below it on a phone.
        if (compact)
          ListenableBuilder(
            listenable: Listenable.merge([state.zoom, state.pinchScale]),
            builder: (context, _) =>
                state.zoom.value == VideoZoom.fit && state.pinchScale.value == 1
                ? TweenAnimationBuilder<double>(
                    tween: Tween(end: visible ? 1 : 0),
                    duration: still ? Duration.zero : PaTokens.osdFade * 2,
                    builder: (context, presence, _) => OsdAmbientBands(
                      engine: engine,
                      presence: AlwaysStoppedAnimation(presence),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        // Shades only: swipes and taps go through to the picture.
        IgnorePointer(
          child: AnimatedOpacity(
            key: const ValueKey('osd'),
            opacity: visible && !(state._tvPanel && state.osd.resting) ? 1 : 0,
            duration: fade,
            child: Stack(
              fit: StackFit.expand,
              children: [
                shade(top: true, height: math.min(340, size.height * .5)),
                shade(
                  top: false,
                  height: math.min(layout.scale * 340, size.height * .6),
                ),
              ],
            ),
          ),
        ),
        // Over the shade, under the controls: their first lines were dimmed
        // together with the picture. A panel of a TV stands in their place.
        if (statsOn &&
            ((placement != OsdPanelPlacement.corner &&
                    placement != OsdPanelPlacement.sheet) ||
                panel == OsdPanel.none))
          StatsOverlay(
            engine: engine,
            zoom: state.zoom,
            titled: !state._tvPanel,
          ),
        // A tall TV panel reaches the title bar. The low panel of a TV names
        // the film itself.
        if (!state._tvPanel &&
            (placement != OsdPanelPlacement.corner || panel == OsdPanel.none))
          Positioned(
            left: compact ? 12 : 24,
            right: compact ? 12 : 24,
            top: 16,
            child: IgnorePointer(
              ignoring: !visible,
              child: SafeArea(
                bottom: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      children: [
                        _OnDrop(
                          visible: visible,
                          duration: fade,
                          child: FocusIconButton(
                            icon: paBackIcon,
                            tooltip: l.back,
                            onPressed: state.exit,
                          ),
                        ),
                        SizedBox(width: compact ? 12 : 16),
                        Expanded(
                          child: _FadeWith(
                            visible: visible,
                            duration: fade,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  req.title,
                                  key: const ValueKey('osd-title'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: PaTokens.text,
                                    fontSize: compact
                                        ? 20
                                        : (state.widget.tvLayout ? 28 : 26),
                                    height: 1.15,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: compact ? -.4 : -.6,
                                    shadows: _overPicture,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                _ChapterLine(state: state),
                              ],
                            ),
                          ),
                        ),
                        // The app's own buttons on one drop; a phone has
                        // them in a row of their own, under the title.
                        if (!compact)
                          if (state.widget.osdActions case final own?)
                            _OnDrop(
                              visible: visible,
                              duration: fade,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: own(context),
                              ),
                            ),
                        if (compact && state.widget.osdActions == null)
                          _OnDrop(
                            visible: visible,
                            duration: fade,
                            child: _MoreButtons(state: state, layout: layout),
                          ),
                      ],
                    ),
                    if (compact && state.widget.osdActions != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _OnDrop(
                          visible: visible,
                          duration: fade,
                          // Long words on a narrow phone: smaller, not cut.
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ...?state.widget.osdActions?.call(context),
                                _MoreButtons(state: state, layout: layout),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        // DSN-053: the controls are not part of the fade: they grow out of
        // the play button as glass (a blur inside a fading layer has
        // nothing to look through).
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            ignoring: !visible,
            child: SafeArea(
              top: false,
              child: PlayerBarHeight(
                height: state.barHeight,
                child: Padding(
                  padding: layout.margin(size),
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: layout.maxWidth),
                      child: _BottomBar(
                        state: state,
                        engine: engine,
                        layout: layout,
                        // Glass is not laid on glass: the sheet stands
                        // in the place of the panel.
                        visible:
                            visible &&
                            !(state._tvPanel && panel != OsdPanel.none),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (panel != OsdPanel.none)
          Positioned.fill(
            child: SafeArea(
              bottom: placement != OsdPanelPlacement.bottom,
              child: Align(
                alignment: switch (placement) {
                  OsdPanelPlacement.side => Alignment.bottomRight,
                  OsdPanelPlacement.bottom => Alignment.bottomCenter,
                  OsdPanelPlacement.corner => Alignment.bottomLeft,
                  OsdPanelPlacement.sheet => Alignment.bottomCenter,
                },
                child: _SheetHeight(
                  height: placement == OsdPanelPlacement.sheet
                      ? state.sheetHeight
                      : null,
                  child: OsdSidePanel(
                    panel: panel,
                    placement: placement,
                    onSelectVideo: engine is VideoTrackEngine
                        ? state.selectVideo
                        : null,
                    onSelectAngle: state.selectAngle,
                    subtitleSettings: state.widget.subtitleSettings,
                    onSubtitleSettings: state.widget.subtitleSettings == null
                        ? null
                        : state.widget.onSubtitleSettings,
                    engine: engine,
                    request: req,
                    osd: state.osd,
                    onClose: state.closePanel,
                    onQuickMenu: state.widget.onQuickMenu,
                    tracks: state.widget.tvActions == null,
                    onSelectSubtitle: state.selectSubtitle,
                    drawnSubtitle: state.drawnSubtitle,
                    onSubtitleFile: state.addSubtitleFile,
                    onPickSubtitleFile: state.widget.pickSubtitleFile == null
                        ? null
                        : state.pickSubtitleFile,
                    onSubtitleDelay: state.setSubtitleDelay,
                    onSubtitleDownloaded: state.addDownloadedSubtitle,
                    subtitleLanguages: state.subtitlePreferences.languages,
                    onSelectAudio: state.selectAudio,
                    onAudioDelay: engine is AudioProcessingEngine
                        ? state.setAudioDelay
                        : null,
                    audioProcessing: state.widget.onAudioProcessing == null
                        ? null
                        : state.widget.audioProcessing,
                    onAudioProcessing: state.changeAudioProcessing,
                    zoom: state.zoom,
                    onZoom: state.setZoom,
                    pinchScale: state.pinchScale,
                    onResetPinch: () => state.pinchScale.value = 1.0,
                    chapters: state.chaptersOf(engine.state.value),
                    onSeek: state.seekTo,
                    statsVisible: state.statsVisible,
                    onStats: state.setStatsVisible,
                    onExportStats: PlayerScreen.statsExporter == null
                        ? null
                        : state.exportStats,
                    speeds: state.widget.speeds,
                    sleepTimer: state.sleepTimer,
                    sleepEndOfItem: state.sleepEndOfItem,
                    sleepStillWatching: state._loadNext != null && !state._live,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Measures the sheet of a TV; other panels are left as they are.
class _SheetHeight extends StatelessWidget {
  const _SheetHeight({required this.height, required this.child});

  final ValueNotifier<double?>? height;
  final Widget child;

  @override
  Widget build(BuildContext context) => switch (height) {
    final height? => PlayerBarHeight(height: height, child: child),
    null => child,
  };
}

/// Words straight on the picture stand on a soft dark of their own.
List<Shadow> get _overPicture => [
  Shadow(color: PaTokens.sunken.withValues(alpha: .75), blurRadius: 14),
  Shadow(color: PaTokens.sunken.withValues(alpha: .5), blurRadius: 3),
];

/// Words and signs of the controls: they fade (Reduce Motion: at once).
class _FadeWith extends StatelessWidget {
  const _FadeWith({
    required this.visible,
    required this.duration,
    required this.child,
  });

  final bool visible;
  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: visible ? 1 : 0,
    duration: duration,
    child: child,
  );
}

/// Buttons over the picture on a drop of glass of their own (DSN-053). The
/// glass gathers and thins out by itself: a blur inside a fading layer has
/// nothing to look through. No glass where there is no button.
class _OnDrop extends StatelessWidget {
  const _OnDrop({
    required this.visible,
    required this.duration,
    required this.child,
  });

  final bool visible;
  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: visible ? 1 : 0),
          duration: duration,
          builder: (context, t, _) => LayoutBuilder(
            builder: (context, box) => t <= .01 || box.maxWidth < 8
                ? const SizedBox.shrink()
                : PaGlassDrops(
                    drops: [PaDrop.capsule(Offset.zero & box.biggest)],
                    presence: t,
                  ),
          ),
        ),
      ),
      _FadeWith(visible: visible, duration: duration, child: child),
    ],
  );
}

/// Chapters, picture in picture, fullscreen: at the right end of the bar,
/// or at the top of a phone, where the bar has no room for them.
class _MoreButtons extends StatelessWidget {
  const _MoreButtons({required this.state, required this.layout});

  final PlayerScreenState state;
  final PlayerBarLayout layout;

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    final size = MediaQuery.sizeOf(context);
    return ValueListenableBuilder<EngineState>(
      valueListenable: state.engine.state,
      builder: (context, s, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (state.pipSupported)
            sideButton(
              layout,
              key: const ValueKey('osd-pip'),
              icon: Icons.picture_in_picture_alt_rounded,
              tooltip: l.pictureInPicture,
              onPressed: state.enterPip,
            ),
          if (state._canTurn(size))
            sideButton(
              layout,
              key: const ValueKey('osd-fullscreen'),
              glyph: size.width > size.height
                  ? PlayerGlyph.shrink
                  : PlayerGlyph.expand,
              tooltip: PlayerBarStrings.of(context).rotate,
              onPressed: state.turn,
            )
          else if (state._isDesktop)
            sideButton(
              layout,
              key: const ValueKey('osd-fullscreen'),
              glyph: state._fullscreen
                  ? PlayerGlyph.shrink
                  : PlayerGlyph.expand,
              tooltip: l.fullscreen,
              onPressed: state.toggleFullscreen,
            ),
          if (state.chaptersOf(s).isNotEmpty)
            sideButton(
              layout,
              key: const ValueKey('osd-chapters'),
              icon: Icons.video_library_outlined,
              tooltip: l.chapters,
              onPressed: () => state.osd.openPanel(OsdPanel.chapters),
            ),
        ],
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.state,
    required this.engine,
    required this.layout,
    required this.visible,
  });
  final PlayerScreenState state;
  final PlayerEngine engine;
  final PlayerBarLayout layout;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        engine.state,
        state.zoom,
        state.sleepTimer,
        ?state.widget.tvChanges,
      ]),
      builder: (context, _) {
        final s = engine.state.value;
        final l = PaPlayerStrings.of(context);
        final bar = PlayerBarStrings.of(context);
        final step = state.widget.seekStep.inSeconds;
        final chapters = state.chaptersOf(s);
        final liveBar = state.widget.liveBar;
        final live = liveBar != null;
        final phone = layout == PlayerBarLayout.phone;
        final next = live ? null : state.nextAction(context);
        // A broadcast with a DVR window goes back and forth too.
        final skips = !live || (state.widget.liveSkips?.call() ?? false);
        // A narrow phone keeps what is used most.
        final ends =
            !live && (!phone || MediaQuery.sizeOf(context).width >= 384);
        final transport = <Widget>[
          if (ends)
            transportButton(
              layout,
              PlayerGlyph.previous,
              key: const ValueKey('osd-previous'),
              tooltip: chapters.length > 1
                  ? bar.previousChapter
                  : bar.fromStart,
              onPressed: state.previous,
            ),
          if (skips)
            transportButton(
              layout,
              PlayerGlyph.back,
              key: const ValueKey('osd-back10'),
              label: '$step',
              tooltip: l.skipBackBy(step),
              onPressed: () => state.seekBy(-state.widget.seekStep),
            ),
          transportButton(
            layout,
            s.playing ? PlayerGlyph.pause : PlayerGlyph.play,
            key: const ValueKey('osd-play'),
            focusNode: state._playFocus,
            progress: live || s.duration <= Duration.zero
                ? null
                : s.position.inMilliseconds / s.duration.inMilliseconds,
            tooltip: s.playing ? l.pause : l.play,
            onPressed: state.togglePlay,
          ),
          if (skips)
            transportButton(
              layout,
              PlayerGlyph.forward,
              key: const ValueKey('osd-fwd10'),
              label: '$step',
              tooltip: l.skipForwardBy(step),
              onPressed: () => state.seekBy(state.widget.seekStep),
            ),
          if (ends)
            transportButton(
              layout,
              PlayerGlyph.next,
              key: const ValueKey('osd-next'),
              // Greyed, not gone: play stays in the middle.
              tooltip: next?.tooltip ?? l.nextEpisode,
              onPressed: next?.run,
            ),
        ];
        final subtitles = sideButton(
          layout,
          key: const ValueKey('osd-subtitles'),
          icon: Icons.subtitles_outlined,
          tooltip: l.subtitles,
          active: s.subtitleTrack != null && !s.subtitleTrack!.isOff,
          onPressed: () => state.osd.openPanel(OsdPanel.subtitles),
        );
        final settings = sideButton(
          layout,
          key: const ValueKey('osd-settings'),
          icon: Icons.settings_rounded,
          tooltip: bar.settings,
          // Something in there is not as usual.
          active:
              s.rate != 1.0 ||
              state.zoom.value != VideoZoom.fit ||
              state.sleepTimer.active,
          onPressed: () => state.osd.openPanel(OsdPanel.settings),
        );
        if (state._tvPanel) {
          return _tvPanel(context, s, l, bar, chapters);
        }
        final desktop = layout == PlayerBarLayout.desktop;
        final more = _MoreButtons(state: state, layout: layout);
        return FocusTraversalGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PlayerBarRow(
                layout: layout,
                visible: visible,
                volume: desktop
                    ? PlayerVolume(
                        // The fade of the sleep timer is not the user's.
                        volume: state._userVolume,
                        onChanged: (v) => state.setVolume(v),
                        onMute: state.toggleMute,
                      )
                    : null,
                leading: desktop
                    ? const []
                    : phone
                    ? [subtitles]
                    : [subtitles, settings],
                transport: transport,
                trailing: desktop
                    ? [subtitles, settings, more]
                    : phone
                    ? [settings]
                    : [more],
              ),
              SizedBox(height: phone ? 6 : 8 * layout.scale),
              AnimatedOpacity(
                opacity: visible ? 1 : 0,
                duration: MediaQuery.of(context).disableAnimations
                    ? Duration.zero
                    : PaTokens.osdFade,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!live && state.widget.timelineHeader != null) ...[
                      state.widget.timelineHeader!(context, s),
                      const SizedBox(height: 6),
                    ],
                    if (live)
                      liveBar(context)
                    else
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: phone ? 8 : 4,
                        ),
                        child: ListenableBuilder(
                          listenable: state.barHeight,
                          builder: (context, _) => Scrubber(
                            key: const ValueKey('osd-scrubber'),
                            inline: true,
                            scale: layout.scale,
                            // Above the whole bar, not over its buttons.
                            previewBottom: state.barHeight.value == null
                                ? null
                                : state.barHeight.value! -
                                      layout
                                          .margin(MediaQuery.sizeOf(context))
                                          .bottom +
                                      8,
                            focusNode: state._scrubberFocus,
                            showFocus: PlayerFocusLook.of(context),
                            position: s.position,
                            duration: s.duration,
                            buffer: s.buffer,
                            onSeek: state.seekTo,
                            onDragging: (v) => state.osd.dragging = v,
                            step: state.widget.seekStep,
                            trickplay: state.request.trickplay,
                            chapters: chapters,
                            chapterName: (i) => chapterTitle(chapters, i, l),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// DSN-082: the drops of the computer's player, led by a remote.
  Widget _tvPanel(
    BuildContext context,
    EngineState s,
    PaPlayerStrings l,
    PlayerBarStrings bar,
    List<PlaybackChapter> chapters,
  ) {
    final next = state.nextTitleAction(context);
    final chapter = chapterIndexAt(chapters, s.position);
    final liveBar = state.widget.liveBar;
    final own = state.widget.tvActions;
    final step = state.widget.seekStep.inSeconds;
    // A broadcast with a DVR window goes back and forth too.
    final skips = liveBar == null || (state.widget.liveSkips?.call() ?? false);
    // The arrow goes from the transport to the first of them.
    var first = own != null;
    FocusNode? firstNode() {
      if (!first) return null;
      first = false;
      return state._tvActions;
    }

    TvPanelAction choose(
      Key key,
      IconData icon,
      String word,
      VoidCallback onPressed, {
      bool active = false,
      FocusNode? node,
    }) => TvPanelAction(
      word: word,
      button: sideButton(
        layout,
        key: key,
        icon: icon,
        tooltip: word,
        active: active,
        focusNode: node,
        scale: TvPlayerPanel.scale,
        onPressed: onPressed,
      ),
    );
    Widget ofApp(
      Key key,
      IconData icon,
      String word,
      VoidCallback onPressed, {
      bool active = false,
      Widget? badge,
    }) {
      final choice = choose(
        key,
        icon,
        word,
        onPressed,
        active: active,
        node: firstNode(),
      );
      return badge == null
          ? choice
          : Stack(
              children: [
                choice,
                PositionedDirectional(end: 0, top: 0, child: badge),
              ],
            );
    }

    void open(OsdPanel p) {
      state._tvLast = p;
      state.osd.openPanel(p);
    }

    return FocusTraversalGroup(
      child: TvPlayerPanel(
        key: const ValueKey('tv-panel'),
        visible: visible,
        resting: state.osd.resting,
        time: formatDuration(s.position),
        title: state.request.title,
        facts: [
          if (chapter >= 0) chapterTitle(chapters, chapter, l),
          if (liveBar == null && endIsAhead(s))
            bar.endsAt(endsAtLabel(context, state.now.value, s)),
        ].join(' · '),
        transport: [
          if (liveBar == null)
            transportButton(
              layout,
              PlayerGlyph.previous,
              key: const ValueKey('osd-previous'),
              scale: TvPlayerPanel.scale,
              tooltip: chapters.length > 1
                  ? bar.previousChapter
                  : bar.fromStart,
              onPressed: state.previous,
            ),
          if (skips)
            transportButton(
              layout,
              PlayerGlyph.back,
              key: const ValueKey('osd-back10'),
              scale: TvPlayerPanel.scale,
              label: '$step',
              tooltip: l.skipBackBy(step),
              onPressed: () => state.seekBy(-state.widget.seekStep),
            ),
          transportButton(
            layout,
            s.playing ? PlayerGlyph.pause : PlayerGlyph.play,
            key: const ValueKey('osd-play'),
            focusNode: state._playFocus,
            // On air there is always all of it.
            progress: liveBar != null
                ? 1
                : s.duration <= Duration.zero
                ? null
                : s.position.inMilliseconds / s.duration.inMilliseconds,
            tooltip: s.playing ? l.pause : l.play,
            scale: TvPlayerPanel.scale,
            onPressed: state.togglePlay,
          ),
          if (skips)
            transportButton(
              layout,
              PlayerGlyph.forward,
              key: const ValueKey('osd-fwd10'),
              focusNode: next == null ? state._tvEdge : null,
              scale: TvPlayerPanel.scale,
              label: '$step',
              tooltip: l.skipForwardBy(step),
              onPressed: () => state.seekBy(state.widget.seekStep),
            ),
          if (next != null)
            transportButton(
              layout,
              PlayerGlyph.next,
              key: const ValueKey('osd-next'),
              focusNode: state._tvEdge,
              scale: TvPlayerPanel.scale,
              tooltip: next.tooltip,
              onPressed: next.run,
            )
          // The ring stays in the middle.
          else if (liveBar == null)
            transportButton(
              layout,
              PlayerGlyph.next,
              key: const ValueKey('osd-next'),
              scale: TvPlayerPanel.scale,
              tooltip: l.nextEpisode,
              onPressed: null,
            ),
        ],
        actions: [
          if (state.skipSegmentOf(s) != null)
            choose(
              const ValueKey('osd-skip-now'),
              Icons.fast_forward_rounded,
              bar.skip,
              state.skipSegment,
              node: state._tvSkip,
            ),
          if (own != null)
            ...own(context, ofApp)
          else ...[
            choose(
              const ValueKey('osd-subtitles'),
              Icons.subtitles_outlined,
              l.subtitles,
              () => open(OsdPanel.subtitles),
              active: s.subtitleTrack != null && !s.subtitleTrack!.isOff,
              node: state._tvActions,
            ),
            choose(
              const ValueKey('osd-audio'),
              Icons.graphic_eq_rounded,
              l.audio,
              () => open(OsdPanel.audio),
            ),
          ],
          if (liveBar == null && chapters.length > 1)
            choose(
              const ValueKey('osd-chapters'),
              Icons.video_library_outlined,
              l.chapters,
              () => open(OsdPanel.chapters),
              node: firstNode(),
            ),
          choose(
            const ValueKey('osd-settings'),
            Icons.more_horiz_rounded,
            bar.more,
            () => open(OsdPanel.settings),
            node: firstNode(),
            active:
                s.rate != 1.0 ||
                state.zoom.value != VideoZoom.fit ||
                state.sleepTimer.active,
          ),
          ...?state.widget.osdActions?.call(context),
        ],
        line:
            liveBar?.call(context) ??
            Scrubber(
              key: const ValueKey('osd-scrubber'),
              inline: true,
              scale: layout.scale,
              focusNode: state._scrubberFocus,
              showFocus: PlayerFocusLook.of(context),
              position: s.position,
              duration: s.duration,
              buffer: s.buffer,
              onSeek: state.seekTo,
              onDragging: (v) => state.osd.dragging = v,
              step: state.widget.seekStep,
              // A mouse on a computer in the TV mode.
              trickplay: state.request.trickplay,
              previewBottom: state.barHeight.value == null
                  ? null
                  : state.barHeight.value! -
                        layout.margin(MediaQuery.sizeOf(context)).bottom -
                        TvPlayerPanel.under +
                        8,
              chapters: chapters,
              chapterName: (i) => chapterTitle(chapters, i, l),
            ),
      ),
    );
  }
}

/// Time left at normal speed.
Duration remainingOf(EngineState s) {
  final left = s.duration - s.position;
  return left.isNegative ? Duration.zero : left;
}

/// Whether «ends at» says anything: at the very end it does not.
bool endIsAhead(EngineState s) => remainingOf(s) >= const Duration(seconds: 1);

/// When the video ends at the current speed, from [now].
DateTime endsAt(DateTime now, EngineState s) {
  final rate = s.rate <= 0 ? 1.0 : s.rate;
  return now.add(
    Duration(milliseconds: (remainingOf(s).inMilliseconds / rate).round()),
  );
}

/// "21:40", or "9:40 PM" in English where the device shows the time so
/// (BUG-606). Written here: the app has the material_ui package, so its
/// MaterialLocalizations are not those of `flutter/material.dart` and the
/// player would find none.
String endsAtLabel(BuildContext context, DateTime now, EngineState s) {
  final at = endsAt(now, s);
  final minute = at.minute.toString().padLeft(2, '0');
  final language = Localizations.maybeLocaleOf(context)?.languageCode ?? 'en';
  if (language != 'en' || MediaQuery.alwaysUse24HourFormatOf(context)) {
    return '${at.hour.toString().padLeft(2, '0')}:$minute';
  }
  final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
  return '$hour:$minute ${at.hour < 12 ? 'AM' : 'PM'}';
}

/// Under the title: the chapter playing now and when the film ends.
class _ChapterLine extends StatelessWidget {
  const _ChapterLine({required this.state});
  final PlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([state.engine.state, state.now]),
      builder: (context, _) {
        final s = state.engine.state.value;
        final chapters = state.chaptersOf(s);
        final i = chapterIndexAt(chapters, s.position);
        final style = TextStyle(
          color: PaTokens.text.withValues(alpha: .88),
          fontSize: 15,
          fontWeight: FontWeight.w500,
          shadows: _overPicture,
        );
        final ends = state.widget.liveBar == null && endIsAhead(s);
        return Wrap(
          spacing: 14,
          children: [
            if (i >= 0 && chapters.length > 1)
              Text(
                chapterTitle(chapters, i, PaPlayerStrings.of(context)),
                key: const ValueKey('osd-chapter'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            if (ends)
              Text(
                PlayerBarStrings.of(context)
                    .endsAt(endsAtLabel(context, state.now.value, s)),
                key: const ValueKey('osd-ends-at'),
                style: style,
              ),
          ],
        );
      },
    );
  }
}
