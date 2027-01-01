// SPDX-License-Identifier: MPL-2.0
//
// The native Twitch player (TWI-014, full builds only), registered as
// `TwitchService.nativePlayer`. `decideTwitchRoute` (ADR-0049) sends a
// target here only in a full build whose signed remote config allows
// native playback; store builds and a switched-off flag keep the official
// embed (TWI-005).
//
// - Live: the usher variant goes through the loopback live proxy of the
//   core (TWI-006); `LivePlaybackController` polls its telemetry for the
//   latency (also in the OSD stats), catch-up, the "Реклама · 0:15" badge
//   (seeking is blocked during an ad; the ad plays as Twitch serves it) and
//   "К эфиру". "Низкая задержка / Стабильно" reopens the stream with the
//   matching libmpv options.
// - Latency (TWI-048, twitch_latency.dart): the delay with a coloured dot
//   in the live bar («≈ 3 с» on a phone), «К эфиру» once it is 2 s over
//   the target, «Догонять автоматически» (on by default, in the latency
//   dialog) plays 1.05–1.1× until back at the target, and after a pause
//   «Догнать эфир» is offered over the video. Never during an ad.
// - Live DVR (TWI-025): ←/→ (±10 s, ±30 s held), double taps and the seek
//   bar over the whole live window the proxy keeps; "−N мин" behind the
//   edge, "В эфир" (End / the remote's "next"). «Смотреть с начала эфира»
//   plays this stream's VOD from 0 (twitch_from_start.dart) and switches to
//   live at the same moment once it reaches the live window.
// - VOD: through the same loopback proxy (usher is HTTPS only, our FFmpeg
//   has no TLS), chapters (TWI-008) on the scrubber, speeds 0.5–3×, progress under
//   `twitch:vod:<id>` like the embed, handoff heartbeats.
// - «К игре» (TWI-027): a VOD that opens with Just Chatting (or other talk,
//   twitch_skip_chatting.dart) gets a top-bar button to the first game
//   chapter; the chapter strip with game covers sits above the scrubber,
//   and on a TV ↑/↓ with the OSD hidden jump between chapters (PageUp /
//   PageDown on a keyboard).
// - Quality: the usher variants, "audio only" included; the choice is
//   remembered.
// - Chat (TWI-012): beside the video on wide screens, below it
//   on a phone in portrait, over the video on a phone in landscape and in
//   "theater" mode; on TV a column that squeezes the video, off by default.
//   Beside the video its width follows a drag of the handle and is
//   remembered (TWI-016).
// - VOD chat replay (TWI-016, full builds, `twitch.chat_replay`): the
//   chat of the recording in the same places, in step with the playhead
//   (replay_feed.dart): seeks redraw it at the new position, pauses stop
//   it, the delay buttons move it ±N s; «Чат записи недоступен» when
//   Twitch gives none.
//
// - Mini player (TWI-051, twitch_mini_player.dart): «Свернуть» in the top
//   bar of a live stream (a swipe down on a phone) moves this very player
//   into a window over the app; a tap on it brings it back with the same
//   engine, proxy session and chat. Not on TV.
//
// The OSD is pa_player's `PlayerScreen` (UI-013) with Twitch buttons in its
// top bar and the live bar in place of the scrubber.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show Listenable, ValueListenable;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaCrescent, PaFold, PaGlass, PaMoonRing;
import 'package:pa_library/pa_library.dart' show RustLibrary;
import 'package:pa_player/pa_player.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../../config.dart';
import '../../errors/friendly_errors.dart' show errorTextOf;
import '../../flavor.dart';
import '../../features/twitch/chat/chat_host.dart';
import '../../features/twitch/chat/chat_model.dart';
import '../../features/twitch/chat/chat_panel.dart';
import '../../features/twitch/chat/mention_notice.dart';
import '../../features/twitch/chat/replay_feed.dart';
import '../../features/twitch/chat/replay_panel.dart';
import '../../l10n/l10n.dart';
import '../../platform/form_factor.dart';
import '../../services/app_services.dart';
import '../../services/preferences.dart';
import '../../theme/kinolune_theme.dart';
import '../../tv_mode/quick_menu/quick_menu.dart' show quickMenuOverFilm;
import '../../twitch/twitch_downloads.dart' show TwitchDuplicateDownload;
import '../../twitch/twitch_from_start.dart';
import '../../twitch/twitch_latency.dart';
import '../../twitch/twitch_mini_player.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_native.dart';
import '../../twitch/twitch_service.dart';
import '../../twitch/twitch_skip_chatting.dart';
import '../../twitch/twitch_watch_host.dart'
    show twitchPlayLinkKind, twitchReplyLinkKind;
import '../../twitch/twitch_watch_remote.dart';
import '../../widgets/error_boundary.dart';
import '../../theme/room.dart' show KRoomBackdrop;
import '../../widgets/art_room.dart';
import '../../widgets/focusable.dart';
import '../../widgets/glass_pill.dart' show FilterPill;
import '../../widgets/hero_scrim.dart' show textOnHero;
import '../../widgets/k_slider.dart';
import '../../widgets/k_waiting.dart';
import '../../widgets/thing_row.dart' show RowButton;
import '../../features/twitch/chat/chat_view.dart'
    show ChatOnPage, ChatOverPicture;
import '../detail_actions.dart';
import '../detail_sections.dart' show GlassBackButton;
import 'channel/channel_links.dart'
    show ChannelLinksData, channelLinkToPhone, loadChannelPanels;
import 'twitch_browse.dart' show openTwitchChannel;
import '../video_opening.dart';
import 'twitch_chat_links.dart';
import 'twitch_clip.dart';
import 'twitch_follow.dart';
import 'twitch_play.dart' show playTwitchVideo;
import 'twitch_record_live.dart';
import 'twitch_tv_panel.dart';
import 'twitch_widgets.dart';
import 'stream_parts.dart';

/// Creates the player engine: [live] is the latency mode of a live stream,
/// null for a VOD.
typedef TwitchEngineFactory = PlayerEngine Function(LiveLatencyMode? live);

/// Opens the live chat of a channel (null: no chat).
typedef TwitchChatFactory = Future<ChatFeed?> Function(
  BuildContext context,
  String login,
);

/// Opens the chat replay of a VOD (TWI-016); null: none.
typedef TwitchReplayFactory = Future<ReplayChatFeed?> Function(
  BuildContext context,
  TwitchPlayTarget target,
);

/// Width of the chat beside the video (TWI-016): dragged, remembered.
/// One setting for the native player and the embed (TWI-041).
const kTwitchChatMinWidth = 260.0;
const kTwitchChatMaxWidth = 640.0;

/// Width of [TwitchChatResizeHandle].
const kTwitchChatHandleWidth = 8.0;

/// The remembered width of the chat beside the video; null: none yet.
Future<double?> readTwitchChatWidth(AppServices services) async {
  try {
    final w = double.tryParse(
      await services.preferences.read(Preferences.twitchChatWidth) ?? '',
    );
    return w?.clamp(kTwitchChatMinWidth, kTwitchChatMaxWidth).toDouble();
  } catch (e) {
    debugPrint('Twitch chat width: $e');
    return null;
  }
}

/// Remembers the width the chat was dragged to.
Future<void> saveTwitchChatWidth(AppServices services, double width) async {
  try {
    await services.preferences.write(
      Preferences.twitchChatWidth,
      width.toStringAsFixed(0),
    );
  } catch (e) {
    debugPrint('Twitch chat width: $e');
  }
}

/// The chat's width beside a video in a row [maxWidth] wide: the dragged
/// [chosen] width, else 30 % of the row (300–420); never over 60 %.
double twitchSideChatWidth(double? chosen, double maxWidth) =>
    (chosen ?? (maxWidth * 0.3).clamp(300.0, 420.0))
        .clamp(
          kTwitchChatMinWidth,
          math.max(kTwitchChatMinWidth, maxWidth * 0.6),
        )
        .toDouble();

/// The VOD of the stream on air on [login] and when the stream started
/// (TWI-025); null: none.
typedef TwitchFindStreamVod = Future<(TwitchVideo, DateTime)?> Function(
  String login,
);

/// VOD speeds (research 06 §6.4: 0.5–3×).
const kTwitchVodSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0];

/// Live plays at 1× (catch-up changes the rate by itself).
const kTwitchLiveSpeeds = [1.0];

/// Registers the native player as `TwitchService.nativePlayer`.
void registerTwitchNativePlayer(
  TwitchService twitch,
  TwitchNativeSource source, {
  TwitchReplayFactory? replay,
}) {
  twitch.nativePlayer = (context, target) =>
      openTwitchNative(context, target, source: source, replay: replay);
}

/// The `TwitchService.nativePlayer` hook: the player for [target].
Future<void> openTwitchNative(
  BuildContext context,
  TwitchPlayTarget target, {
  required TwitchNativeSource source,
  TwitchEngineFactory? engineFactory,
  TwitchChatFactory? chat,
  TwitchFindStreamVod? findStreamVod,
  TwitchReplayFactory? replay,
}) {
  Services.read(context).music.pause();
  VideoOpening.drop(forVideo: true);
  // TWI-051: a live stream can go into the shell's mini window.
  final mini = TwitchMiniPlayerController.maybeOf(context);
  if (target.isLive &&
      mini != null &&
      FormFactorScope.of(context) != FormFactor.tv) {
    return mini.open(
      context,
      target,
      (key, stateKey, onMinimize) => ErrorBoundary(
        key: key,
        name: 'twitch-player',
        child: TwitchPlayerScreen(
          key: stateKey,
          target: target,
          source: source,
          engineFactory: engineFactory,
          chat: chat,
          findStreamVod: findStreamVod,
          replay: replay,
          onMinimize: onMinimize,
        ),
      ),
    );
  }
  return Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      // BUG-026: a failure while building is an error screen, not a gray
      // window.
      builder: (_) => ErrorBoundary(
        name: 'twitch-player',
        child: TwitchPlayerScreen(
          target: target,
          source: source,
          engineFactory: engineFactory,
          chat: chat,
          findStreamVod: findStreamVod,
          replay: replay,
        ),
      ),
    ),
  );
}

/// The engine of the app: media_kit with the live options of [live].
PlayerEngine defaultTwitchEngine(AppServices services, LiveLatencyMode? live) {
  final base = services.playerEngineFactory;
  if (base != null) return base(video: true);
  if (live == null) return MediaKitEngine.create(video: true);
  return MediaKitEngine(
    mpvOptions: {...MediaKitEngine.defaultMpvOptions, ...liveMpvOptions(live)},
  );
}

/// The chat of the core: signed in when the user is (TWI-024), else
/// anonymous and read-only; the demo and the player lab get the made-up
/// chat.
Future<ChatFeed?> defaultTwitchChat(BuildContext context, String login) async {
  final services = Services.read(context);
  try {
    await RustLibrary.ensureInitialized();
    if (!context.mounted) return null;
    final paused =
        services.twitchChatPauseAnimations.value ||
        MediaQuery.disableAnimationsOf(context);
    var thirdParty = true;
    try {
      thirdParty =
          (await services.twitchChatSettings.ensureLoaded()).thirdPartyEmotes;
    } catch (e) {
      debugPrint('Twitch chat settings: $e');
    }
    if (!context.mounted) return null;
    final options = await chatOptions(
      context,
      animate: !paused,
      thirdPartyEmotes: thirdParty,
    );
    return await openTwitchChatFeed(
      services,
      login,
      options,
      demo: AppConfig.demo || twitchLabOrigin(AppConfig.twitchLab) != null,
    );
  } catch (e) {
    debugPrint('Twitch chat: $e');
    return null;
  }
}

/// Where the chat goes.
enum TwitchChatLayout {
  /// Hidden (or a VOD: no live chat).
  none,

  /// A column beside the video (desktop, tablet, TV).
  side,

  /// Below the video (phone in portrait).
  below,

  /// Over the right side of the video (phone in landscape, theater).
  overlay,
}

/// The column of the chat on a TV, 480 px of a 1920 frame (DSN-072,
/// docs/design/tv-mode.md 10.8): the frame of the stream moves aside for it.
const twitchTvChatWidth = 240.0;

/// The chat layout for a player of [size] on [formFactor].
TwitchChatLayout twitchChatLayout({
  required Size size,
  required FormFactor formFactor,
  required bool chatOn,
  required bool theater,
  bool pip = false,
}) {
  // A picture-in-picture window shows only the video (PLAY-AND-008).
  if (!chatOn || pip) return TwitchChatLayout.none;
  if (formFactor == FormFactor.tv) return TwitchChatLayout.side;
  if (size.height > size.width) return TwitchChatLayout.below;
  if (theater || !twitchWideLayout(size, formFactor)) {
    return TwitchChatLayout.overlay;
  }
  return TwitchChatLayout.side;
}

/// Room for the chat beside the video: a desktop window or a tablet
/// (shortest side ≥ 600) at least 840 wide; a phone in landscape is not.
bool twitchWideLayout(Size size, FormFactor formFactor) =>
    size.width >= 840 &&
    (formFactor != FormFactor.phone || size.shortestSide >= 600);

String _latencyPreference(LiveLatencyMode m) =>
    m == LiveLatencyMode.stable ? 'stable' : 'low';

class TwitchPlayerScreen extends StatefulWidget {
  const TwitchPlayerScreen({
    super.key,
    required this.target,
    required this.source,
    this.engineFactory,
    this.chat,
    this.findStreamVod,
    this.replay,
    this.onMinimize,
  });

  final TwitchPlayTarget target;
  final TwitchNativeSource source;

  /// Engines; null: [defaultTwitchEngine].
  final TwitchEngineFactory? engineFactory;

  /// Live chat; null: [defaultTwitchChat].
  final TwitchChatFactory? chat;

  /// The VOD of the stream on air ("watch from the start"); null:
  /// [currentStreamVod] through Helix.
  final TwitchFindStreamVod? findStreamVod;

  /// The chat replay of a VOD (TWI-016, full builds); null: none.
  final TwitchReplayFactory? replay;

  /// «Свернуть» into the mini window (TWI-051); null: not offered.
  final VoidCallback? onMinimize;

  @override
  State<TwitchPlayerScreen> createState() => TwitchPlayerScreenState();
}

/// Public for tests.
class TwitchPlayerScreenState extends State<TwitchPlayerScreen>
    implements TwitchMiniPlayable {
  late final AppServices _services;
  TwitchNativeStream? _stream;
  TwitchQuality? _quality;
  LiveLatencyMode _mode = LiveLatencyMode.lowLatency;
  TwitchLiveSession? _live;

  /// The proxy in front of the VOD variant (no telemetry).
  TwitchLiveSession? _vod;
  LivePlaybackController? _controller;
  final List<LivePlaybackController> _retired = [];

  /// «Догонять автоматически» and the offer after a pause (TWI-048); live
  /// only.
  TwitchLatencyController? _latency;
  PlayerEngine? _engine;
  TwitchVodProgress? _progress;
  Object? _error;

  /// The current player (a new one per quality or mode) and its OSD: the
  /// chat over the video steps aside while the controls are shown.
  GlobalKey<PlayerScreenState> _playerKey = GlobalKey();
  OsdController? _osd;
  final ValueNotifier<bool> _osdVisible = ValueNotifier(true);
  Duration? _resumeAt;

  /// VOD speed carried over to the next engine (quality change).
  double _rate = 1.0;

  /// VOD chapters (TWI-008): the caller's, else the stored ones.
  List<TwitchChapter> _chapters = const [];

  /// «Смотреть с начала эфира» (TWI-025): this stream's VOD plays instead
  /// of the live proxy until it catches up with the live window.
  TwitchFromStart? _fromStart;
  var _fromStartBusy = false;
  Timer? _fromStartTimer;
  var _checkingCatchUp = false;

  ChatFeed? _chat;
  // TWI-037: «Ссылки канала» beside the side chat; null: nothing to show.
  ChannelLinksData? _links;

  /// The chat of the VOD (TWI-016), fed by the engine's position.
  ReplayChatFeed? _replay;
  PlayerEngine? _replayEngine;

  /// Chat width beside the video; null: the default share of the window.
  double? _chatWidth;
  var _chatStarted = false;

  /// TWI-052: mentions that came while the chat was hidden, and the last
  /// line that answered or named the user then.
  final _missedMentions = ValueNotifier<int>(0);
  final _addressed = ValueNotifier<ChatLine?>(null);
  bool? _chatOn;
  var _theater = false;

  bool get isLive => widget.target.isLive;

  /// The live proxy plays (not the VOD from the start).
  bool get playingLive => isLive && _fromStart == null;

  /// «Смотреть с начала эфира» is on.
  TwitchFromStart? get fromStart => _fromStart;
  TwitchQuality? get quality => _quality;
  LiveLatencyMode get mode => _mode;
  LivePlaybackController? get liveController => _controller;
  TwitchLatencyController? get latency => _latency;

  /// The VOD chat replay, when it is open (tests).
  ReplayChatFeed? get replay => _replay;
  @override
  PlayerEngine? get engine => _engine;

  /// The live chat feed (tests: the same one after the mini window).
  ChatFeed? get chatFeed => _chat;

  /// TWI-051: the controls go away in the mini window and come back with
  /// the player.
  @override
  void miniChanged(bool mini) {
    final player = _playerKey.currentState;
    if (player == null) return;
    // The app around the window is not held on its side (BUG-729).
    if (mini) player.letTurn();
    final osd = player.osd;
    osd.closePanel();
    mini ? osd.hide() : osd.show();
  }

  /// «Свернуть» is offered: a live stream in a shell, not on TV.
  bool _canMinimize(BuildContext context) =>
      isLive &&
      widget.onMinimize != null &&
      FormFactorScope.of(context) != FormFactor.tv;

  // UI-065: no interface sounds while this video plays.
  final _quietSounds = UiSounds.instance.holdQuiet();

  @override
  void initState() {
    super.initState();
    _services = Services.read(context);
    final id = widget.target.videoId;
    if (id != null) {
      _progress = TwitchVodProgress(
        videoId: id,
        saveProgress: _services.keepsPlace,
        handoff: _services.handoff,
        clock: _services.clock,
      );
    }
    _resumeAt = widget.target.startAt;
    _chapters = widget.target.chapters;
    if (isLive) _latency = TwitchLatencyController(clock: _services.clock);
    unawaited(_start());
    unawaited(_loadLinks());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _announceWatching();
    });
  }

  /// TWI-038: a TV or a computer playing a live stream tells the family
  /// (a phone then offers its chat); the latency follows the player.
  void _announceWatching({Duration? latency}) {
    final login = widget.target.login;
    if (!isLive || login == null || login.isEmpty) return;
    if (FormFactorScope.of(context) == FormFactor.phone) return;
    final channel = _services.twitch.channelOf(login);
    _services.twitchWatch.startWatching(
      TwitchWatchState(
        login: login,
        userId: channel.userId,
        displayName: channel.displayName,
        title: widget.target.title,
        latencyMs: latency?.inMilliseconds,
      ),
    );
    _watching = true;
  }

  bool _watching = false;
  ValueListenable<LiveStatus>? _watchStatus;

  void _onWatchStatus() {
    if (_watchStatus?.value case final status?) {
      _behindLive.value = TwitchLatencyView.of(status).showGoLive;
    }
    final latency = _watchStatus?.value.latency;
    if (latency != null && _watching) _announceWatching(latency: latency);
  }

  /// TWI-037: the channel's panels (GQL, full builds) and the links of its
  /// description, for the «Ссылки канала» tab of the side chat.
  Future<void> _loadLinks() async {
    final login = widget.target.login;
    if (login == null || login.isEmpty) return;
    try {
      final channel = _services.twitch.channelOf(login);
      final panels = await loadChannelPanels(
        channel.userId ?? await channelIdFromChat(() => mounted ? _chat : null),
      );
      if (!mounted) return;
      final data = ChannelLinksData.of(channel.description, panels);
      if (twitchHasLinks(data)) setState(() => _links = data);
    } catch (e) {
      debugPrint('Twitch channel links of $login: $e');
    }
  }

  /// TWI-042: a VOD without chapters (or with only the "≈" one) gets them
  /// from Twitch GQL when the signed config allows; they are stored and
  /// shown on the scrubber and in the chapter list once they arrive.
  Future<void> _fetchVodChapters(String id) async {
    if (_chapters.any((c) => !c.approximate)) return;
    try {
      final found = await _services.twitch.backend.vodChapters(
        id,
        login: widget.target.login,
      );
      if (!mounted || found.isEmpty || _sameChapters(found, _chapters)) return;
      setState(() => _chapters = found);
    } catch (e) {
      debugPrint('Twitch GQL chapters of $id: $e');
    }
  }

  static bool _sameChapters(List<TwitchChapter> a, List<TwitchChapter> b) =>
      a.length == b.length &&
      [
        for (var i = 0; i < a.length; i++)
          a[i].gameId == b[i].gameId &&
              a[i].start == b[i].start &&
              a[i].approximate == b[i].approximate,
      ].every((same) => same);

  Future<void> _start() async {
    final prefs = _services.preferences;
    try {
      final stream = await widget.source.resolve(widget.target);
      final pref = await prefs.read(Preferences.twitchQuality);
      final mode = await prefs.read(Preferences.twitchLatencyMode);
      final catchUp = await prefs.read(Preferences.twitchAutoCatchUp);
      final id = widget.target.videoId;
      if (id != null && _chapters.isEmpty) {
        try {
          _chapters = await _services.twitch.backend.chapters(id);
        } catch (e) {
          debugPrint('Twitch chapters of $id: $e');
        }
      }
      if (!mounted) return;
      final q = pickQuality(stream, pref);
      if (q == null) throw const TwitchNativeError('unavailable');
      _mode = mode == 'stable'
          ? LiveLatencyMode.stable
          : LiveLatencyMode.lowLatency;
      if (isLive) {
        _latency?.autoCatchUpOn = twitchAutoCatchUpFrom(catchUp);
        _live = widget.source.startLive(q.url, _mode);
      } else {
        _vod = widget.source.openVod(q.url);
      }
      setState(() {
        _stream = stream;
        _quality = q;
        _error = null;
      });
      if (id != null) unawaited(_fetchVodChapters(id));
    } catch (e) {
      debugPrint('Twitch native playback: $e');
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_chatStarted) return;
    if (!isLive) {
      // TWI-016: the store build has no replay code at all.
      if (!AppFlavor.twitchNative || widget.replay == null) return;
      _chatStarted = true;
      _chatOn ??= FormFactorScope.of(context) != FormFactor.tv;
      unawaited(_loadChatWidth());
      unawaited(_openReplay());
      return;
    }
    _chatStarted = true;
    _chatOn ??= FormFactorScope.of(context) != FormFactor.tv;
    unawaited(_loadChatWidth());
    unawaited(_openChat());
  }

  Future<void> _loadChatWidth() async {
    final w = await readTwitchChatWidth(_services);
    if (w != null && mounted) setState(() => _chatWidth = w);
  }

  /// The chat beside the video was dragged to [width] (remembered when
  /// the drag ends).
  void setChatWidth(double width, {bool save = false}) {
    final w = width.clamp(kTwitchChatMinWidth, kTwitchChatMaxWidth);
    if (w != _chatWidth) setState(() => _chatWidth = w);
    if (save) unawaited(saveTwitchChatWidth(_services, w));
  }

  Future<void> _openReplay() async {
    final open = widget.replay;
    if (open == null) return;
    ReplayChatFeed? feed;
    try {
      feed = await open(context, widget.target);
    } catch (e) {
      debugPrint('Twitch chat replay: $e');
    }
    if (!mounted) {
      feed?.close();
      return;
    }
    if (feed == null) return;
    setState(() => _replay = feed);
    final e = _engine;
    if (e != null) _followEngine(e);
  }

  /// Feeds the replay with the position of [engine] (the current one).
  void _followEngine(PlayerEngine engine) {
    if (identical(engine, _replayEngine)) return;
    _unfollowEngine();
    if (_replay == null) return;
    _replayEngine = engine;
    engine.state.addListener(_onEngineState);
    _onEngineState();
  }

  void _unfollowEngine() {
    try {
      _replayEngine?.state.removeListener(_onEngineState);
    } catch (_) {
      // The old engine is disposed already.
    }
    _replayEngine = null;
  }

  void _onEngineState() {
    final e = _replayEngine;
    if (e == null) return;
    _replay?.update(e.state.value.position);
  }

  Future<void> _openChat() async {
    final login = widget.target.login;
    if (login == null) return;
    final feed = await (widget.chat ?? defaultTwitchChat)(context, login);
    if (!mounted) {
      feed?.close();
      return;
    }
    setState(() => _chat = feed);
    // Now the chat can tell whose channel it is.
    if (feed != null &&
        _links == null &&
        _services.twitch.channelOf(login).userId == null) {
      unawaited(_loadLinks());
    }
  }

  /// After a sign-in from the chat: open it again, now signed in. The old
  /// panel's controller closes the old feed.
  void _reopenChat() {
    setState(() => _chat = null);
    unawaited(_openChat());
  }

  void _attachOsd() {
    final osd = _playerKey.currentState?.osd;
    if (osd == null || identical(osd, _osd)) return;
    _detachOsd();
    _osd = osd..addListener(_onOsd);
    _onOsd();
  }

  void _detachOsd() {
    try {
      _osd?.removeListener(_onOsd);
    } catch (_) {
      // The old player disposed its controller already.
    }
    _osd = null;
  }

  void _onOsd() => _osdVisible.value = _osd?.visible ?? false;

  @override
  void dispose() {
    _quietSounds();
    _services.sleepTimer.cancel();
    _unfollowEngine();
    _replay?.close();
    _detachOsd();
    _osdVisible.dispose();
    _progress?.close();
    _fromStartTimer?.cancel();
    _fromStart?.close();
    _retireController();
    for (final c in _retired) {
      unawaited(c.dispose());
    }
    _latency?.dispose();
    _watchStatus?.removeListener(_onWatchStatus);
    if (_watching) {
      _services.twitchWatch.stopWatching(login: widget.target.login);
    }
    _live?.close();
    _vod?.close();
    _missedMentions.dispose();
    _behindLive.dispose();
    _addressed.dispose();
    // The panel owns the chat controller; the feed is ours.
    _chat?.close();
    final twitch = _services.twitch;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => twitch.progressChanged(),
    );
    super.dispose();
  }

  void _retireController() {
    final c = _controller;
    _controller = null;
    _latency?.detach();
    if (c != null) _retired.add(c);
  }

  /// A new engine and player for the current quality and mode.
  void _reopen() {
    final e = _engine;
    if (!isLive && e != null) {
      final pos = e.state.value.position;
      if (pos > Duration.zero) _resumeAt = pos;
      _rate = e.state.value.rate;
    }
    _retireController();
    setState(() {
      _playerKey = GlobalKey();
    });
    // The old player is gone after this frame: its controller can go too.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final old = [..._retired];
      _retired.clear();
      for (final c in old) {
        unawaited(c.dispose());
      }
    });
  }

  /// Picks another usher variant (remembered for next time).
  Future<void> setQuality(TwitchQuality q) async {
    if (q == _quality) return;
    _quality = q;
    _live?.setVariant(q.url);
    _vod?.setVariant(q.url);
    _reopen();
    await _services.preferences.write(
      Preferences.twitchQuality,
      qualityPreference(q),
    );
  }

  /// "Низкая задержка" / "Стабильно" (remembered).
  Future<void> setMode(LiveLatencyMode m) async {
    if (m == _mode || !playingLive) return;
    _mode = m;
    _live?.setMode(m);
    _reopen();
    await _services.preferences.write(
      Preferences.twitchLatencyMode,
      _latencyPreference(m),
    );
  }

  /// "К эфиру" (also from the start: the VOD gives way to live). Not
  /// during an ad: it plays as Twitch serves it (ADR-0052).
  Future<void> goToLive() async {
    if (_fromStart != null) return leaveFromStart();
    _latency?.dismissOffer();
    final c = _controller;
    if (c != null) await twitchGoLive(c);
  }

  /// «Догонять автоматически» (remembered; TWI-048).
  Future<void> setAutoCatchUp(bool on) async {
    final latency = _latency;
    if (latency == null || latency.autoCatchUp.value == on) return;
    latency.autoCatchUpOn = on;
    if (mounted) setState(() {});
    await _services.preferences.write(
      Preferences.twitchAutoCatchUp,
      twitchAutoCatchUpValue(on),
    );
  }

  /// A DVR seek of the live stream or of the VOD from the start (TWI-025).
  void liveSeekBy(Duration delta) {
    final f = _fromStart;
    if (f != null) {
      unawaited(_fromStartSeek(f, delta));
      return;
    }
    _controller?.seekBy(delta);
  }

  /// The seek bar: to the program date-time [at].
  Future<void> liveSeekTo(DateTime at) async {
    await _controller?.seekTo(at);
  }

  void _onSeekResult(LiveSeekResult? r) {
    if (r == null || !mounted) return;
    final l = context.l10n;
    final text = r.error == 'ad'
        ? l.twitchPlayerSeekAd
        : r.stoppedAtAd
        ? l.twitchPlayerStoppedAtAd
        : null;
    if (text == null) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<(TwitchVideo, DateTime)?> _findStreamVod(String login) =>
      (widget.findStreamVod ??
      (name) => currentStreamVod(
        _services.twitch.backend,
        _services.twitch.channelOf(name),
      ))(login);

  /// «Смотреть с начала эфира»: this stream's VOD from 0 through the core
  /// proxy; the live proxy keeps its window meanwhile.
  Future<void> watchFromStart() async {
    final login = widget.target.login;
    final live = _live;
    if (!isLive || login == null || live == null) return;
    if (_fromStart != null || _fromStartBusy) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!(_controller?.status.value.seekAllowed ?? true)) {
      messenger?.showSnackBar(SnackBar(content: Text(l.twitchPlayerSeekAd)));
      return;
    }
    setState(() => _fromStartBusy = true);
    TwitchLiveSession? session;
    LiveTelemetry? watch;
    try {
      final found = await _findStreamVod(login);
      if (!mounted) return;
      if (found == null) {
        messenger?.showSnackBar(
          SnackBar(content: Text(l.twitchPlayerFromStartNoVod)),
        );
        return;
      }
      final (vod, started) = found;
      // DSN-033: Home's Continue card of this VOD keeps its title,
      // channel and thumbnail.
      unawaited(_services.twitch.rememberVod(vod));
      final stream = await widget.source.resolve(
        TwitchPlayTarget.vod(vod.id, login: login),
      );
      final current = _quality;
      final q = pickQuality(
        stream,
        current == null ? null : qualityPreference(current),
      );
      if (q == null) throw const TwitchNativeError('unavailable');
      session = widget.source.openVod(q.url);
      final telemetry = session.telemetry();
      if (telemetry is! LiveSeeker) {
        throw const TwitchNativeError('unavailable');
      }
      final start = await (telemetry as LiveSeeker).seekToFirst(t0: started);
      if (!start.ok) throw TwitchNativeError(start.error ?? 'unavailable');
      watch = live.telemetry();
      if (!mounted) return;
      _fromStart = TwitchFromStart(
        session: session,
        telemetry: telemetry,
        liveTelemetry: watch,
        video: vod,
        started: started,
      );
      session = null;
      watch = null;
      _reopen();
      _fromStartTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(checkCatchUp()),
      );
    } catch (e) {
      debugPrint('Twitch from the start: $e');
      messenger?.showSnackBar(
        SnackBar(content: Text(l.twitchPlayerFromStartFailed)),
      );
    } finally {
      session?.close();
      unawaited(watch?.close());
      if (mounted) setState(() => _fromStartBusy = false);
    }
  }

  /// Compares the VOD's playhead with the live window; switches to live
  /// once it is inside. Public for tests (the timer calls it every second).
  Future<void> checkCatchUp() async {
    final f = _fromStart;
    if (f == null || _checkingCatchUp) return;
    _checkingCatchUp = true;
    try {
      final s = _engine?.state.value;
      final ahead = s == null
          ? 0.0
          : (s.buffer - s.position).inMicroseconds / 1e6;
      final vod = await f.telemetry.report(
        cacheAhead: ahead < 0 ? 0 : ahead,
        rate: s?.rate ?? 1.0,
      );
      final live = await f.liveTelemetry.report(cacheAhead: 0, rate: 1.0);
      if (!mounted || !identical(f, _fromStart)) return;
      if (vod?.playhead != null) f.playhead.value = vod!.playhead;
      if (live != null) f.live.value = live;
      final step = fromStartStep(
        vodPlayhead: f.playhead.value,
        windowStart: live?.dvr?.start,
        edge: live?.edge,
        target: live?.target ?? const Duration(seconds: 3),
      );
      switch (step) {
        case FromStartStep.stay:
          break;
        case FromStartStep.toWindow:
          await leaveFromStart(at: f.playhead.value);
        case FromStartStep.toLive:
          await leaveFromStart();
      }
    } finally {
      _checkingCatchUp = false;
    }
  }

  /// Back to the live proxy: at [at] in its window (caught up), else at
  /// the edge.
  Future<void> leaveFromStart({DateTime? at}) async {
    final f = _fromStart;
    if (f == null) return;
    _fromStartTimer?.cancel();
    _fromStartTimer = null;
    final watch = f.liveTelemetry;
    if (at != null && watch is LiveSeeker) {
      final r = await (watch as LiveSeeker).seek(at: at);
      if (!r.ok) await watch.resetPlayhead();
    } else {
      await watch.resetPlayhead();
    }
    if (!identical(f, _fromStart)) return;
    _fromStart = null;
    f.close();
    if (mounted) _reopen();
  }

  Future<void> _fromStartSeek(TwitchFromStart f, Duration delta) async {
    final at = f.playhead.value;
    final telemetry = f.telemetry;
    if (at == null || telemetry is! LiveSeeker) return;
    final r = await (telemetry as LiveSeeker).seek(at: at.add(delta));
    if (!r.ok || !identical(f, _fromStart)) return;
    if (r.at != null) f.playhead.value = r.at;
    await _engine?.open([f.session.playlistUrl], autoLoadSubtitles: false);
  }

  /// Seeks the VOD through the player (progress, OSD).
  void seekTo(Duration position) => _playerKey.currentState?.seekTo(position);

  /// «К игре» (TWI-027): the first game chapter after a talk opening; null
  /// when the VOD does not open with talk.
  TwitchChapter? get firstGame => isLive ? null : firstGameAfterTalk(_chapters);

  /// «Пропустить болтовню»: to the start of [firstGame].
  void skipChatting() {
    final game = firstGame;
    if (game != null) seekTo(game.start);
  }

  void toggleChat() => setState(() => _chatOn = !(_chatOn ?? true));

  void toggleTheater() => setState(() => _theater = !_theater);

  PlayerEngine _createEngine() {
    final factory =
        widget.engineFactory ??
        (LiveLatencyMode? m) => defaultTwitchEngine(_services, m);
    final engine = factory(playingLive ? _mode : null);
    if (!isLive && _rate != 1.0) unawaited(engine.setRate(_rate));
    _engine = engine;
    if (_replay != null) _followEngine(engine);
    final live = _live;
    if (live != null && playingLive) {
      final latency = _latency ??= TwitchLatencyController(
        clock: _services.clock,
      );
      final c = LivePlaybackController(
        engine: engine,
        telemetry: TwitchCatchUpTelemetry.wrap(
          live.telemetry(),
          autoCatchUp: latency.autoCatchUp,
          clock: _services.clock,
        ),
        url: live.playlistUrl,
      )..startPolling();
      c.lastSeek.addListener(() => _onSeekResult(c.lastSeek.value));
      latency.attach(engine: engine.state, status: c.status);
      _watchStatus?.removeListener(_onWatchStatus);
      _watchStatus = c.status..addListener(_onWatchStatus);
      _controller = c;
    }
    return engine;
  }

  String _title(BuildContext context) {
    final l = context.l10n;
    final login = widget.target.login;
    final channel = login == null || login.isEmpty
        ? null
        : _services.twitch.channelOf(login).displayName;
    if (isLive) return channel ?? l.twitchEmbedTitle;
    final title = widget.target.title;
    if (title != null && title.isNotEmpty) return title;
    return channel == null
        ? l.twitchPlayerVod
        : '$channel · ${l.twitchPlayerVod}';
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final q = _quality;
    Widget body;
    if (error != null) {
      body = _Failed(
        error: error,
        target: widget.target,
        onRetry: () {
          setState(() => _error = null);
          unawaited(_start());
        },
      );
    } else if (q == null) {
      body = _Opening(login: widget.target.login, lamp: _lampUrl);
    } else {
      body = _layout(context, _player(context, q));
      // TWI-051: a swipe down minimizes on a phone.
      if (_canMinimize(context) &&
          !TwitchMiniMode.of(context) &&
          FormFactorScope.of(context) == FormFactor.phone) {
        body = _SwipeDownToMinimize(state: this, child: body);
      }
    }
    // The page of the player is lit like any other (DSN-054): the stream
    // throws its light on the chat beside it. The video keeps its black.
    return Scaffold(
      key: const ValueKey('twitch-player'),
      backgroundColor: KColors.sunken,
      body: KRoomBackdrop(base: KColors.bgBase, child: body),
    );
  }

  /// The frame Twitch keeps of the stream or the recording: its light. The
  /// moving picture is not measured, so the light stands still beside words
  /// that are read for hours.
  String? get _lampUrl {
    final login = widget.target.login ?? '';
    final twitch = _services.twitch;
    if (isLive) {
      if (login.isEmpty) return null;
      final channel = twitch.channelOf(login);
      return twitch.liveOf(channel)?.preview(640, 360) ?? channel.bannerUrl;
    }
    return login.isEmpty ? null : twitch.channelOf(login).bannerUrl;
  }

  Widget _player(BuildContext context, TwitchQuality q) {
    final live = _live;
    final request = PlayRequest(
      uri:
          _fromStart?.session.playlistUrl ??
          (live ?? _vod)?.playlistUrl ??
          q.url,
      title: _title(context),
      startPositionMs: isLive ? 0 : (_resumeAt?.inMilliseconds ?? 0),
      chapters: isLive || _chapters.isEmpty
          ? null
          : playbackChapters(_chapters),
    );
    final progress = _progress;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _attachOsd();
    });
    final login = widget.target.login;
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    return Stack(
      fit: StackFit.expand,
      children: [
        // TWI-040: Alt+X makes a clip on a computer; the player's own keys
        // go first, the chat panel is outside.
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (node, event) {
            if (!isLive ||
                login == null ||
                login.isEmpty ||
                !isTwitchClipShortcut(event)) {
              return KeyEventResult.ignored;
            }
            unawaited(makeTwitchClip(context, login));
            return KeyEventResult.handled;
          },
          child: PlayerScreen(
            loudness: Services.read(context).loudness,
            key: _playerKey,
            request: request,
            engineFactory: ({bool video = true}) => _createEngine(),
            onProgress: progress == null ? (_, _) {} : progress.report,
            onFinished: progress == null
                ? null
                : () => progress.finished(
                    _engine?.state.value.duration.inMilliseconds ?? 0,
                  ),
            seekStep: Duration(seconds: _services.skipSeconds.value),
            // From the start the VOD may play faster to catch up.
            speeds: playingLive ? kTwitchLiveSpeeds : kTwitchVodSpeeds,
            osdActions: tv ? _tvOwnActions : _osdActions,
            // DSN-072: the panel of a film, with what a stream has.
            tvLayout: tv,
            onQuickMenu: quickMenuOverFilm(context),
            tvActions: tv ? _tvActions : null,
            tvChanges: tv
                ? Listenable.merge([
                    _missedMentions,
                    _behindLive,
                    _services.twitch,
                  ])
                : null,
            liveBar: isLive ? _liveBar : null,
            canSeek: playingLive
                ? () => _controller?.status.value.seekAllowed ?? true
                : null,
            onLiveSeek: isLive ? liveSeekBy : null,
            // Back and forth within the DVR window, once there is one.
            liveSkips: () => _controller?.status.value.canRewind ?? false,
            onGoLive: isLive ? () => unawaited(goToLive()) : null,
            // PLAY-022: the app's timer; it goes on over a quality switch
            // (a new player), «в конце серии» is not offered on Twitch.
            sleepTimer: _services.sleepTimer,
            sleepEndOfItem: false,
            arrowChapters:
                !isLive &&
                _chapters.length > 1 &&
                FormFactorScope.of(context) == FormFactor.tv,
            // TWI-021: «вниз» on the remote.
            onArrowDown: FormFactorScope.of(context) == FormFactor.tv
                ? () => unawaited(openTvPanel(context))
                : null,
            timelineHeader: isLive || _chapters.length < 2
                ? null
                : (context, s) => TwitchChapterStrip(
                    chapters: _chapters,
                    duration: s.duration,
                    position: s.position,
                    onSeek: seekTo,
                    height: FormFactorScope.of(context) == FormFactor.tv
                        ? 40
                        : 30,
                  ),
          ),
        ),
        if (q.audioOnly) _AudioOnlyNote(login: login),
        if (playingLive) _AdBadgeLayer(state: this),
        if (playingLive && _latency != null)
          TwitchCatchUpOffer(
            offer: _latency!.offer,
            onCatchUp: () => unawaited(goToLive()),
            onDismiss: _latency!.dismissOffer,
          ),
        // TWI-035: «● REC» stays on the video with the OSD hidden.
        if (AppFlavor.twitchArchive &&
            isLive &&
            (widget.target.login ?? '').isNotEmpty)
          TwitchRecordingBadge(
            login: widget.target.login!,
            userId: _services.twitch.channelOf(widget.target.login!).userId,
          ),
      ],
    );
  }

  /// The live viewer count beside LIVE (TWI-044); null without a channel.
  Widget? _viewers() {
    final login = widget.target.login;
    if (!widget.target.isLive || login == null || login.isEmpty) return null;
    final twitch = _services.twitch;
    final channel = twitch.channelOf(login);
    return LiveViewerCount(
      key: const ValueKey('twitch-player-viewers'),
      login: login,
      userId: channel.userId,
      stream: twitch.liveOf(channel),
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      color: KColors.onArt,
    );
  }

  Widget _liveBar(BuildContext context) {
    final f = _fromStart;
    if (f != null) {
      return TwitchFromStartBar(fromStart: f, onGoLive: goToLive);
    }
    final c = _controller;
    if (c == null) return const SizedBox(height: 48);
    return TwitchLiveBar(
      status: c.status,
      viewers: _viewers(),
      onGoLive: goToLive,
      onSeekTo: c.canSeek ? liveSeekTo : null,
      onFromStart: widget.target.login == null ? null : watchFromStart,
      fromStartBusy: _fromStartBusy,
      goLive: FormFactorScope.of(context) != FormFactor.tv,
    );
  }

  var _followsAsked = false;

  /// Behind the broadcast: the panel of a TV has the way back.
  final _behindLive = ValueNotifier(false);

  /// DSN-072: what to choose on the panel of a TV, each with its word. Back
  /// to the broadcast comes first, while there is a way back.
  List<Widget> _tvActions(BuildContext context, TvChoose choose) {
    final l = context.l10n;
    final behind = isLive && _fromStart == null && _behindLive.value;
    final hasChat = (isLive && _chat != null) || _replay != null;
    final on = _chatOn ?? true;
    final missed = _missedMentions.value;
    final twitch = _services.twitch;
    final login = widget.target.login ?? '';
    final follows = twitch.followsOnTwitch(login);
    // Not known yet: Twitch is asked once.
    if (follows == null && twitch.account != null && !_followsAsked) {
      _followsAsked = true;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(twitch.refreshFollowed()),
      );
    }
    return [
      if (behind)
        choose(
          const ValueKey('twitch-go-live'),
          Icons.sensors_rounded,
          l.twitchPlayerGoLive,
          () => unawaited(goToLive()),
        ),
      if (hasChat)
        choose(
          const ValueKey('twitch-chat-toggle'),
          on ? Icons.chat_bubble_rounded : Icons.chat_bubble_outline_rounded,
          l.twitchChatUxTabChat,
          toggleChat,
          active: on,
          badge: !on && missed > 0 ? _Missed(missed) : null,
        ),
      choose(
        const ValueKey('twitch-options'),
        Icons.tune_rounded,
        l.twitchPlayerQuality,
        () => unawaited(_openOptions(this.context)),
      ),
      if (login.isNotEmpty && twitch.account != null)
        choose(
          const ValueKey('twitch-follow'),
          follows ?? false
              ? Icons.favorite_rounded
              : Icons.favorite_outline_rounded,
          l.twitchFollow,
          () => unawaited(
            followOnTwitch(
              this.context,
              twitch.channelOf(login),
              unfollow: follows ?? false,
            ),
          ),
          active: follows ?? false,
        ),
    ];
  }

  /// The buttons of the panel of a TV that draw themselves.
  List<Widget> _tvOwnActions(BuildContext context) {
    final login = widget.target.login ?? '';
    return [
      // Mounted always: the menu of the stream starts the recording there.
      if (AppFlavor.twitchArchive &&
          isLive &&
          login.isNotEmpty &&
          _services.visibleArchive != null)
        TwitchRecordLiveButton(
          key: _recordKey,
          login: login,
          userId: _services.twitch.channelOf(login).userId,
          onlyRecording: true,
        ),
      ..._skipChattingAction(context),
    ];
  }

  /// TWI-027: past the talk at the start, while it plays.
  List<Widget> _skipChattingAction(BuildContext context) {
    final l = context.l10n;
    final game = firstGame;
    final engine = _engine;
    return [
      if (game != null && engine != null)
        ValueListenableBuilder<EngineState>(
          valueListenable: engine.state,
          builder: (context, s, _) {
            if (s.position >= game.start - const Duration(seconds: 2)) {
              return const SizedBox.shrink();
            }
            return Tooltip(
              message: l.twitchSkipChattingTooltip(
                game.gameName ?? l.twitchPlayerVod,
                formatLength(game.start),
              ),
              child: KButton(
                key: const ValueKey('twitch-skip-chatting'),
                onPressed: skipChatting,
                icon: Icons.sports_esports_rounded,
                label: l.twitchSkipChatting,
              ),
            );
          },
        ),
    ];
  }

  /// The buttons over the picture (DSN-054): what is used while watching —
  /// the mini window, «К игре», the heart, the chat — and one for everything
  /// that is set once: quality, delay, a clip, recording.
  List<Widget> _osdActions(BuildContext context) {
    final l = context.l10n;
    final minimize = widget.onMinimize;
    final login = widget.target.login ?? '';
    return [
      ..._skipChattingAction(context),
      OnGlass(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 2,
          children: [
            // TWI-051: the stream goes on in a window over the app.
            if (minimize != null &&
                _canMinimize(context) &&
                !TwitchMiniMode.of(context))
              DetailRoundButton(
                key: const ValueKey('twitch-minimize'),
                label: l.twitchMiniMinimize,
                icon: Icons.picture_in_picture_alt_rounded,
                onPressed: minimize,
              ),
            // TWI-035: what is being recorded says so and can be stopped.
            if (AppFlavor.twitchArchive &&
                isLive &&
                login.isNotEmpty &&
                _services.visibleArchive != null)
              TwitchRecordLiveButton(
                key: _recordKey,
                login: login,
                userId: _services.twitch.channelOf(login).userId,
                onlyRecording: true,
              ),
            // TWI-033: follow the channel on Twitch.
            if (login.isNotEmpty && _services.twitch.account != null)
              TwitchFollowButton(channel: _services.twitch.channelOf(login)),
            if ((isLive && _chat != null) || _replay != null)
              ValueListenableBuilder<int>(
                valueListenable: _missedMentions,
                builder: (context, missed, _) {
                  final on = _chatOn ?? true;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      DetailRoundButton(
                        key: const ValueKey('twitch-chat-toggle'),
                        label: on
                            ? l.twitchPlayerHideChat
                            : missed > 0
                            ? l.twitchPlayerShowChatMentions(missed)
                            : l.twitchPlayerShowChat,
                        icon: Icons.chat_bubble_outline_rounded,
                        selectedIcon: Icons.chat_bubble_rounded,
                        selected: on,
                        onPressed: toggleChat,
                      ),
                      if (!on && missed > 0)
                        PositionedDirectional(
                          end: 0,
                          top: 0,
                          child: _Missed(missed),
                        ),
                    ],
                  );
                },
              ),
            Builder(
              builder: (context) => DetailRoundButton(
                key: const ValueKey('twitch-options'),
                label: l.twitchPlayerOptions,
                icon: Icons.tune_rounded,
                onPressed: () => unawaited(
                  // The page's own context: the controls may hide while
                  // the menu is open.
                  _openOptions(this.context, anchor: boxOf(context)),
                ),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  /// The button that records: it also starts from the options.
  final _recordKey = GlobalKey<TwitchRecordLiveButtonState>(
    debugLabel: 'twitch-record',
  );

  DetailMenuSection _qualitySection(AppLocalizations l) =>
      DetailMenuSection(title: l.twitchPlayerQuality, [
        for (final q in _stream?.qualities ?? const <TwitchQuality>[])
          DetailMenuEntry(
            key: ValueKey('twitch-quality-${q.id}'),
            icon: Icons.check_rounded,
            selected: q == _quality,
            label: qualityLabel(l, q),
            onPick: () => setQuality(q),
          ),
      ]);

  DetailMenuSection _delaySection(AppLocalizations l) =>
      DetailMenuSection(title: l.twitchPlayerLatencyMode, [
        for (final m in LiveLatencyMode.values)
          DetailMenuEntry(
            key: ValueKey('twitch-mode-${m.name}'),
            icon: Icons.check_rounded,
            selected: m == _mode,
            label: m == LiveLatencyMode.lowLatency
                ? l.twitchPlayerLowLatency
                : l.twitchPlayerStable,
            onPick: () => setMode(m),
          ),
        // TWI-048: «Догонять автоматически», on or off by itself.
        if (_latency case final latency?)
          DetailMenuEntry(
            key: const ValueKey('twitch-auto-catch-up'),
            icon: Icons.check_rounded,
            selected: latency.autoCatchUp.value,
            label: l.twitchLatencyAutoCatchUp,
            onPick: () => setAutoCatchUp(!latency.autoCatchUp.value),
          ),
      ]);

  Future<void> _openOptions(BuildContext context, {Rect? anchor}) {
    final l = context.l10n;
    final login = widget.target.login ?? '';
    final twitch = _services.twitch;
    final wide = twitchWideLayout(
      MediaQuery.sizeOf(context),
      FormFactorScope.of(context),
    );
    final hasChat = (isLive && _chat != null) || _replay != null;
    return showDetailMenu(
      context,
      label: l.twitchPlayerOptions,
      anchor: anchor,
      sections: [
        DetailMenuSection([
          // TWI-040: a clip of the last seconds (store and full builds).
          if (isLive && login.isNotEmpty)
            ?twitchClipEntry(context, twitch, login),
          // TWI-035: record this broadcast (full builds, archive open).
          if (_recordKey.currentState case final record?
              when !record.isRecording)
            DetailMenuEntry(
              key: const ValueKey('twitch-record-live'),
              icon: Icons.fiber_manual_record_rounded,
              label: l.twitchRecordLive,
              onPick: record.start,
            ),
          // TWI-017: download this VOD (full builds, config allows).
          if (AppFlavor.twitchArchive &&
              !isLive &&
              _services.twitchDownloads != null)
            DetailMenuEntry(
              key: const ValueKey('twitch-download'),
              icon: Icons.download_rounded,
              label: l.twitchDownload,
              onPick: () => _download(context),
            ),
          if (hasChat && wide && (_chatOn ?? true))
            DetailMenuEntry(
              key: const ValueKey('twitch-theater'),
              icon: _theater
                  ? Icons.check_rounded
                  : Icons.view_sidebar_outlined,
              label: l.twitchPlayerTheater,
              onPick: toggleTheater,
            ),
        ]),
        _qualitySection(l),
        if (playingLive) _delaySection(l),
      ],
    );
  }

  /// Queues the VOD, or one of its chapters, for download (TWI-017).
  Future<void> _download(BuildContext context) async {
    final downloads = _services.twitchDownloads;
    final videoId = widget.target.videoId;
    if (downloads == null || videoId == null) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final chapters = widget.target.chapters
        .where((c) => !c.approximate)
        .toList();
    // null: the whole VOD.
    TwitchChapter? part;
    if (chapters.length > 1) {
      final choice = await pickInWindow<(TwitchChapter?,)>(
        context,
        title: l.twitchDownload,
        choices: [
          (
            value: (null,),
            key: const ValueKey('twitch-download-whole'),
            icon: Icons.movie_outlined,
            title: l.twitchDownloadWhole,
            detail: null,
          ),
          for (final (i, c) in chapters.indexed)
            (
              value: (c,),
              key: ValueKey('twitch-download-chapter-$i'),
              icon: Icons.sports_esports_outlined,
              title: c.gameName ?? c.gameId,
              detail: formatLength(c.start),
            ),
        ],
      );
      if (choice == null) return;
      part = choice.$1;
    }
    try {
      await downloads.download(
        videoId: videoId,
        start: part?.start,
        // A chapter without an end runs to the end of the VOD.
        end: part == null ? null : part.end ?? const Duration(days: 30),
        partLabel: part?.gameName,
      );
      messenger?.showSnackBar(SnackBar(content: Text(l.twitchDownloadAdded)));
    } on TwitchDuplicateDownload {
      // TWI-019: saved or queued already (06 §4.3 deduplication).
      messenger?.showSnackBar(
        SnackBar(content: Text(l.twitchDownloadDuplicate)),
      );
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text(l.twitchDownloadError(errorTextOf(l, e)))),
      );
    }
  }

  Future<void> _chooseQuality(BuildContext context) => showDetailMenu(
    context,
    label: context.l10n.twitchPlayerQuality,
    sections: [_qualitySection(context.l10n)],
  );

  /// The information panel of a TV (TWI-021): what plays, the chapters,
  /// quality, latency, the chat and the phone.
  Future<void> openTvPanel(BuildContext context) async {
    if (_quality == null || _tvPanelOpen) return;
    _tvPanelOpen = true;
    _playerKey.currentState?.osd.hide();
    try {
      await showTwitchTvPanel(context, model: () => _tvPanelModel(context));
    } finally {
      _tvPanelOpen = false;
    }
  }

  var _tvPanelOpen = false;

  TwitchTvPanelModel _tvPanelModel(BuildContext context) {
    final l = context.l10n;
    final login = widget.target.login ?? '';
    final twitch = _services.twitch;
    final live = isLive && login.isNotEmpty
        ? twitch.liveOf(twitch.channelOf(login))
        : null;
    final position = _engine?.state.value.position ?? Duration.zero;
    final toPhone = channelLinkToPhone;
    final hasChat = (isLive && _chat != null) || _replay != null;
    return TwitchTvPanelModel(
      title: _title(context),
      category: isLive ? live?.gameName : null,
      chapters: isLive || _chapters.length < 2 ? const [] : _chapters,
      position: position,
      onChapter: seekTo,
      quality: qualityLabel(l, _quality!),
      onQuality: () => _chooseQuality(context),
      latency: !playingLive
          ? null
          : _mode == LiveLatencyMode.lowLatency
          ? l.twitchPlayerLowLatency
          : l.twitchPlayerStable,
      onLatency: () => _chooseMode(context),
      chatOn: hasChat ? _chatOn ?? true : null,
      onChat: toggleChat,
      onReply: toPhone == null || !isLive || login.isEmpty
          ? null
          : () => toPhone(widget.target.url, kind: twitchReplyLinkKind),
      onPhone: toPhone == null || (isLive && login.isEmpty)
          ? null
          : () => toPhone(
              isLive
                  ? widget.target.url
                  : '${widget.target.url}?t=${position.inSeconds}s', // l10n-ignore
              kind: twitchPlayLinkKind,
            ),
    );
  }

  Future<void> _chooseMode(BuildContext context) => showDetailMenu(
    context,
    label: context.l10n.twitchPlayerLatencyMode,
    sections: [_delaySection(context.l10n)],
  );

  /// The player and the chat move between layouts without being rebuilt:
  /// a new player would mean a new engine, a new chat panel a second
  /// listener of the feed.
  final GlobalKey _videoKey = GlobalKey(debugLabel: 'twitch-video');
  final GlobalKey _chatKey = GlobalKey(debugLabel: 'twitch-chat');

  Widget _layout(BuildContext context, Widget player) {
    final video = KeyedSubtree(
      key: _videoKey,
      child: ArtRoomSource(
        backdropUrl: _lampUrl,
        posterUrl: null,
        seed: 'live-${widget.target.login}',
        child: ColoredBox(
          color: KColors.sunken,
          child: KeyedSubtree(
            key: const ValueKey('twitch-player-video'),
            child: player,
          ),
        ),
      ),
    );
    // A constant false in store builds: the replay panel is not compiled
    // in (TWI-016, ADR-0041).
    final replay = AppFlavor.twitchNative ? _replay : null;
    final ChatFeed? feed = isLive ? _chat : replay;
    if (feed == null) {
      return Stack(fit: StackFit.expand, children: [video]);
    }
    final f = FormFactorScope.of(context);
    final links = _links;
    final chat = KeyedSubtree(
      key: _chatKey,
      child: ChatOnPage(
        key: ObjectKey(feed),
        child: replay != null && !isLive
            ? TwitchReplayChatPanel(
                key: const ValueKey('twitch-player-chat'),
                feed: replay,
              )
            : TwitchAppChatPanel(
                key: const ValueKey('twitch-player-chat'),
                feed: feed,
                onReopen: widget.chat == null ? _reopenChat : null,
                missedMentions: _missedMentions,
                onAddressed: (line) => _addressed.value = line,
                // TWI-037: the links of the channel; a TV opens no links.
                links: f == FormFactor.tv
                    ? null
                    : twitchChatLinks(
                        links,
                        'https://www.twitch.tv/${widget.target.login ?? ''}', // l10n-ignore
                      ),
                linkCount: links?.links.length ?? 0,
              ),
      ),
    );
    return ValueListenableBuilder<bool>(
      valueListenable: SystemPip.instance.active,
      builder: (context, pip, _) => LayoutBuilder(
        builder: (context, c) {
          // TWI-051: the mini window shows only the video too.
          final videoOnly = pip || TwitchMiniMode.of(context);
          final layout = twitchChatLayout(
            size: c.biggest,
            formFactor: f,
            chatOn: _chatOn ?? true,
            theater: _theater,
            pip: videoOnly,
          );
          // UI-080: half open, the film and the chat lie on two sides of the
          // fold.
          final fold = twitchFold(context, c.biggest);
          switch (layout) {
            case TwitchChatLayout.none:
              // Hidden, not removed: it keeps its lines and its listener.
              return Stack(
                fit: StackFit.expand,
                children: [
                  video,
                  // Its tickers stop: emotes cost nothing, and the panel
                  // counts the mentions the user does not see (TWI-052).
                  Offstage(
                    child: ExcludeFocus(
                      child: TickerMode(enabled: false, child: chat),
                    ),
                  ),
                  if (!videoOnly && f != FormFactor.desktop)
                    SafeArea(
                      child: Align(
                        alignment: AlignmentDirectional.topEnd,
                        child: Padding(
                          padding: EdgeInsets.all(f == FormFactor.tv ? 48 : 12),
                          child: ChatMentionNotice(
                            line: _addressed,
                            ownLogin: feed.ownLogin,
                            onTap: f == FormFactor.tv ? null : toggleChat,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            case TwitchChatLayout.below:
              return Column(
                children: [
                  SafeArea(
                    bottom: false,
                    // 16:9, but tall enough for the player's controls
                    // (a phone's 16:9 strip is ~200 dp).
                    child: SizedBox(
                      height: fold != null && fold.horizontal
                          ? fold.first.height -
                                MediaQuery.paddingOf(context).top
                          : math.max(
                              c.maxWidth * 9 / 16,
                              math.min(c.maxHeight * 0.45, 340.0),
                            ),
                      child: video,
                    ),
                  ),
                  if (fold != null && fold.horizontal)
                    SizedBox(height: fold.bounds.height),
                  Expanded(child: chat),
                ],
              );
            case TwitchChatLayout.side:
              final tv = f == FormFactor.tv;
              final book = fold != null && !fold.horizontal;
              final width = tv
                  ? twitchTvChatWidth
                  : book
                  ? fold.second.width
                  : twitchSideChatWidth(_chatWidth, c.maxWidth);
              return Row(
                children: [
                  Expanded(child: video),
                  // TWI-016: drag to resize (a pointer device; TV and
                  // touch keep the default width).
                  if (book)
                    SizedBox(width: fold.bounds.width)
                  else if (!tv)
                    TwitchChatResizeHandle(
                      // From the state, not this build: several drag
                      // events may come before the next frame.
                      onDrag: (dx) => setChatWidth((_chatWidth ?? width) - dx),
                      onEnd: () =>
                          setChatWidth(_chatWidth ?? width, save: true),
                    ),
                  SizedBox(
                    width: width,
                    child: SafeArea(
                      left: false,
                      // A TV may cut the edges of the picture.
                      minimum: tv
                          ? const EdgeInsets.only(
                              top: 12,
                              right: 14,
                              bottom: 16,
                            )
                          : EdgeInsets.zero,
                      child: chat,
                    ),
                  ),
                ],
              );
            case TwitchChatLayout.overlay:
              final width = fold != null && !fold.horizontal
                  ? fold.second.width
                  : f == FormFactor.phone
                  ? c.maxWidth * 0.38
                  : (c.maxWidth * 0.3).clamp(300.0, 420.0);
              return Stack(
                fit: StackFit.expand,
                children: [
                  video,
                  Positioned(
                    key: const ValueKey('twitch-chat-overlay'),
                    top: 0,
                    right: 0,
                    bottom: 0,
                    width: width + ChatShade.feather,
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _osdVisible,
                      builder: (context, osd, child) => IgnorePointer(
                        ignoring: osd,
                        child: AnimatedOpacity(
                          opacity: osd ? 0 : 1,
                          duration: const Duration(milliseconds: 200),
                          child: child,
                        ),
                      ),
                      child: ChatShade(child: chat),
                    ),
                  ),
                ],
              );
          }
        },
      ),
    );
  }
}

/// UI-080: the fold that divides [room]; null when the player does not have
/// the whole window.
PaFold? twitchFold(BuildContext context, Size room) =>
    room == MediaQuery.sizeOf(context) ? PaFold.of(context) : null;

/// The chat over the picture: a shade without an edge. It is at its full
/// strength before the first letter: the soft part ([feather]) lies on the
/// picture beside the chat and is not a part of its width.
class ChatShade extends StatelessWidget {
  const ChatShade({super.key, required this.child});

  /// How wide the shade comes in, before the chat.
  static const feather = 72.0;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shade = ChatOverPicture.shade;
    return Row(
      children: [
        SizedBox(
          width: feather,
          height: double.infinity,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: AlignmentDirectional.centerStart,
                  end: AlignmentDirectional.centerEnd,
                  colors: [
                    // Eased at both ends: no line where it begins.
                    for (final share in const [
                      .0,
                      .06,
                      .26,
                      .54,
                      .82,
                      .96,
                      1.0,
                    ])
                      shade.withValues(alpha: shade.a * share),
                  ],
                  stops: const [0, .14, .32, .5, .7, .88, 1],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ColoredBox(
            color: shade,
            child: SafeArea(left: false, child: ChatOverPicture(child: child)),
          ),
        ),
      ],
    );
  }
}

/// The edge between the video and the chat beside it (TWI-016): drag to
/// resize. The native player and the embed (TWI-041) share it.
class TwitchChatResizeHandle extends StatelessWidget {
  const TwitchChatResizeHandle({
    super.key,
    required this.onDrag,
    required this.onEnd,
  });

  final ValueChanged<double> onDrag;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.l10n.twitchChatResize,
    waitDuration: const Duration(milliseconds: 600),
    child: MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        key: const ValueKey('twitch-chat-resize'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) => onEnd(),
        // The full height of the row: a Row gives its children no height.
        child: SizedBox(
          width: kTwitchChatHandleWidth,
          height: double.infinity,
          // A short grip in the middle says that the edge moves.
          child: Center(
            child: SizedBox(
              width: 3,
              height: 34,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: KColors.overlay(.22),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// `1080p60 (source)`, `720p60`, `Audio only`.
String qualityLabel(AppLocalizations l, TwitchQuality q) {
  if (q.audioOnly) return l.twitchPlayerAudioOnly;
  final name = q.label.replaceAll(RegExp(r'\s*\(source\)$'), '');
  return q.isSource ? l.twitchPlayerSource(name) : name;
}

/// `0:15`.
String _clock(Duration d) {
  final s = (d.inMilliseconds / 1000).ceil();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// "−45 с", "−12 мин": how far behind the live edge.
String twitchBehindLabel(AppLocalizations l, Duration behind) =>
    behind < const Duration(minutes: 1)
    ? l.twitchPlayerBehindSeconds(behind.inSeconds)
    : l.twitchPlayerBehindMinutes(behind.inMinutes);

/// `1:12:05` / `12:05`.
String _position(Duration d) {
  final s = d.inSeconds;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
}

/// «В ЭФИРЕ»: the red dot at the live edge; behind it the dot is grey, and a
/// tap goes live.
class _LiveBadge extends StatelessWidget {
  const _LiveBadge({required this.atEdge, this.onGoLive});

  final bool atEdge;
  final VoidCallback? onGoLive;

  @override
  Widget build(BuildContext context) {
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    final badge = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: tv ? 10 : 8,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: atEdge
                  ? KColors.live
                  : KColors.onArt.withValues(alpha: .45),
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          context.l10n.twitchPlayerLive,
          style: TextStyle(
            color: KColors.onArt.withValues(alpha: atEdge ? 1 : .8),
            fontSize: tv ? 19 : 14,
            // DSN-049: the weight and tracking of LiveBadge.
            fontWeight: FontWeight.w600,
            letterSpacing: .2,
            shadows: _overPicture,
          ),
        ),
      ],
    );
    if (atEdge || onGoLive == null) return badge;
    return MinTapTarget(
      child: KFocusable(
        key: const ValueKey('twitch-live-badge'),
        onActivate: onGoLive,
        radius: 999,
        light: false,
        semanticLabel: context.l10n.twitchPlayerGoLive,
        builder: (context, _) => badge,
      ),
    );
  }
}

/// Words that stand on the picture itself.
const _overPicture = [Shadow(blurRadius: 10), Shadow(blurRadius: 3)];

/// Mentions that came while the chat was hidden.
class _Missed extends StatelessWidget {
  const _Missed(this.count);

  final int count;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      key: const ValueKey('twitch-chat-toggle-mentions'),
      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: KColors.focusFill,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          color: KColors.focusLabel,
          fontSize: 11,
          height: 1.1,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

/// The delay behind the broadcast (TWI-048): a dot coloured by how far
/// behind (on time, behind, far behind), «Задержка 2.5 с» («≈ 3 с» on a
/// phone, larger on a TV). Catching up is silent: a rate that comes and goes
/// reads as a fault (BUG-158).
class TwitchLatencyIndicator extends StatelessWidget {
  const TwitchLatencyIndicator({super.key, required this.view});

  final TwitchLatencyView view;

  /// The dot's colour for [level].
  static Color levelColor(TwitchLatencyLevel level) => switch (level) {
    // On time: nothing to be told by a colour.
    TwitchLatencyLevel.live => KColors.onArt.withValues(alpha: .6),
    TwitchLatencyLevel.behind => KColors.statusWarning,
    TwitchLatencyLevel.far => KColors.statusProblem,
  };

  @override
  Widget build(BuildContext context) {
    final seconds = view.seconds;
    final round = view.roundSeconds;
    if (seconds == null || round == null) return const SizedBox.shrink();
    final l = context.l10n;
    final form = FormFactorScope.of(context);
    final tv = form == FormFactor.tv;
    final label = form == FormFactor.phone
        ? l.twitchLatencyShort(round)
        : l.twitchPlayerLatency(seconds);
    final size = tv ? 20.0 : 15.0;
    final dot = tv ? 12.0 : 8.0;
    return Semantics(
      label: [
        l.twitchLatencySemantics(round),
        if (view.catchingUp) l.twitchLatencyCatchingUp,
      ].join(', '),
      excludeSemantics: true,
      child: Row(
        key: const ValueKey('twitch-latency-indicator'),
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            key: const ValueKey('twitch-latency-dot'),
            duration: const Duration(milliseconds: 300),
            width: dot,
            height: dot,
            decoration: BoxDecoration(
              color: levelColor(view.level),
              shape: BoxShape.circle,
            ),
          ),
          // A number is never cut: with large text on a phone, where it has no
          // room, the dot says it alone.
          Flexible(
            child: _WholeOrNothing(
              child: Padding(
                padding: EdgeInsets.only(left: tv ? 10 : 8),
                child: Text(
                  label,
                  key: const ValueKey('twitch-latency'),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: KColors.onArt.withValues(alpha: .86),
                    fontSize: size,
                    shadows: _overPicture,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// [child] where it fits in one piece, else nothing.
class _WholeOrNothing extends SingleChildRenderObjectWidget {
  const _WholeOrNothing({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderWholeOrNothing();
}

class _RenderWholeOrNothing extends RenderProxyBox {
  bool _fits = true;

  @override
  void performLayout() {
    final c = child!..layout(const BoxConstraints(), parentUsesSize: true);
    _fits = c.size.width <= constraints.maxWidth + .5;
    size = constraints.constrain(_fits ? c.size : Size.zero);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_fits) super.paint(context, offset);
  }
}

/// «Догнать эфир» over the video after a pause (TWI-048): how far behind,
/// the button (focused on a TV) and a close button.
class TwitchCatchUpOffer extends StatelessWidget {
  const TwitchCatchUpOffer({
    super.key,
    required this.offer,
    required this.onCatchUp,
    required this.onDismiss,
  });

  /// How far behind; null: nothing offered.
  final ValueListenable<Duration?> offer;
  final VoidCallback onCatchUp;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Duration?>(
      valueListenable: offer,
      builder: (context, behind, _) {
        if (behind == null) return const SizedBox.shrink();
        final l = context.l10n;
        final tv = FormFactorScope.of(context) == FormFactor.tv;
        return SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 72, 16, 16),
              child: PaGlass(
                key: const ValueKey('twitch-catch-up-offer'),
                borderRadius: BorderRadius.circular(999),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(22, 8, 8, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          l.twitchLatencyBehindOffer(_position(behind)),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: KColors.onArt,
                            fontSize: tv ? 20 : 15,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      KButton(
                        key: const ValueKey('twitch-catch-up'),
                        autofocus: tv,
                        primary: true,
                        onPressed: onCatchUp,
                        icon: Icons.skip_next_rounded,
                        label: l.twitchLatencyCatchUpAction,
                      ),
                      const SizedBox(width: 4),
                      RowButton(
                        key: const ValueKey('twitch-catch-up-dismiss'),
                        label: l.twitchLatencyDismiss,
                        onPressed: onDismiss,
                        icon: Icons.close_rounded,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The live bar in place of the scrubber: LIVE, the delay and "К эфиру";
/// with a DVR window (TWI-025) a seek bar over it, "−N мин" behind the
/// edge and «Смотреть с начала эфира».
class TwitchLiveBar extends StatelessWidget {
  const TwitchLiveBar({
    super.key,
    required this.status,
    required this.onGoLive,
    this.viewers,
    this.onSeekTo,
    this.onFromStart,
    this.fromStartBusy = false,
    this.goLive = true,
  });

  /// «To live» stands here; false: on the panel of a TV.
  final bool goLive;

  final ValueListenable<LiveStatus> status;
  final VoidCallback onGoLive;

  /// The live viewer count beside LIVE (TWI-044, [LiveViewerCount]).
  final Widget? viewers;

  /// A seek in the DVR window; null: no seek bar.
  final ValueChanged<DateTime>? onSeekTo;

  /// «Смотреть с начала эфира»; null: no button.
  final VoidCallback? onFromStart;
  final bool fromStartBusy;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ValueListenableBuilder<LiveStatus>(
      valueListenable: status,
      builder: (context, s, _) {
        final latency = s.latency;
        final behind = s.behind;
        final rewound =
            s.rewound ||
            (behind != null && behind > s.target + const Duration(seconds: 5));
        final dvr = s.dvr;
        final seek = onSeekTo;
        final view = TwitchLatencyView.of(s);
        final line = seek != null && dvr != null && s.canRewind
            ? _DvrSeekBar(window: dvr, onSeekTo: seek)
            : null;
        final delay = rewound && behind != null
            ? Text(
                twitchBehindLabel(l, behind),
                key: const ValueKey('twitch-behind'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: KColors.onArt,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              )
            : latency != null
            ? TwitchLatencyIndicator(view: view)
            : null;
        final badge = _LiveBadge(
          atEdge: s.atLiveEdge || (latency == null && !rewound),
          onGoLive: s.canGoLive ? onGoLive : null,
        );
        final actions = <Widget>[
          if (onFromStart != null)
            fromStartBusy
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: KWaiting(size: 24),
                  )
                : RowButton(
                    key: const ValueKey('twitch-from-start'),
                    label: l.twitchPlayerFromStartTooltip,
                    onPressed: s.seekAllowed ? onFromStart : null,
                    icon: Icons.history_rounded,
                  ),
          if (goLive && view.showGoLive)
            TwitchGoLiveButton(onPressed: onGoLive),
        ];
        // DSN-047: the bar of a film — what is left, the line, what is
        // right of it — with the broadcast's words instead of the times.
        return LayoutBuilder(
          builder: (context, box) {
            final oneRow = box.maxWidth >= 640;
            final row = SizedBox(
              height: 48,
              child: Row(
                key: const ValueKey('twitch-live-bar'),
                children: [
                  badge,
                  const SizedBox(width: 12),
                  if (oneRow && line != null) ...[
                    if (delay != null)
                      // Room for «Задержка 12.5 с», so the line stands still.
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 132),
                        child: delay,
                      ),
                    const SizedBox(width: 8),
                    Expanded(child: line),
                    const SizedBox(width: 8),
                    ?viewers,
                  ] else ...[
                    if (viewers case final v?) ...[
                      v,
                      const SizedBox(width: 12),
                    ],
                    Expanded(child: delay ?? const SizedBox.shrink()),
                  ],
                  ...actions,
                ],
              ),
            );
            if (oneRow || line == null) return row;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [line, row],
            );
          },
        );
      },
    );
  }
}

/// «К эфиру», quiet like the rest of the bar (DSN-047).
class TwitchGoLiveButton extends StatelessWidget {
  const TwitchGoLiveButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => MinTapTarget(
    child: FilterPill(
      key: const ValueKey('twitch-go-live'),
      label: context.l10n.twitchPlayerGoLive,
      selected: false,
      onTap: onPressed,
    ),
  );
}

/// The seek bar over the live DVR window: the left end is the oldest
/// moment kept, the right end the live edge.
class _DvrSeekBar extends StatefulWidget {
  const _DvrSeekBar({required this.window, required this.onSeekTo});

  final LiveDvrWindow window;
  final ValueChanged<DateTime> onSeekTo;

  @override
  State<_DvrSeekBar> createState() => _DvrSeekBarState();
}

class _DvrSeekBarState extends State<_DvrSeekBar> {
  /// Seconds from the window start while the thumb is dragged.
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final w = widget.window;
    final length = w.length.inMilliseconds / 1000;
    final behind = (w.behind?.inMilliseconds ?? 0) / 1000;
    final value = (_drag ?? length - behind).clamp(0.0, length);
    final l = context.l10n;
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        activeTrackColor: KColors.onArt,
        inactiveTrackColor: KColors.onArt.withValues(alpha: .24),
        thumbColor: KColors.onArt,
        overlayColor: KColors.onArt.withValues(alpha: .24),
        trackHeight: 7,
      ),
      child: KSlider(
        key: const ValueKey('twitch-dvr-slider'),
        pill: true,
        value: value,
        max: length,
        semanticLabel: l.twitchPlayerDvrSlider,
        semanticFormatterCallback: (v) => twitchBehindLabel(
          l,
          Duration(milliseconds: ((length - v) * 1000).round()),
        ),
        onChanged: (v) => setState(() => _drag = v),
        onChangeEnd: (v) {
          setState(() => _drag = null);
          widget.onSeekTo(
            w.start.add(Duration(milliseconds: (v * 1000).round())),
          );
        },
      ),
    );
  }
}

/// The bar while the stream plays from the start (TWI-025): where in the
/// stream, how far behind live, and «К эфиру».
class TwitchFromStartBar extends StatelessWidget {
  const TwitchFromStartBar({
    super.key,
    required this.fromStart,
    required this.onGoLive,
  });

  final TwitchFromStart fromStart;
  final VoidCallback onGoLive;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([fromStart.playhead, fromStart.live]),
      builder: (context, _) {
        final at = fromStart.playhead.value;
        final edge = fromStart.live.value?.edge;
        final parts = [
          l.twitchPlayerFromStart,
          if (at != null) _position(at.difference(fromStart.started)),
          if (at != null && edge != null && edge.isAfter(at))
            twitchBehindLabel(l, edge.difference(at)),
        ];
        return SizedBox(
          height: 48,
          child: Row(
            key: const ValueKey('twitch-from-start-bar'),
            children: [
              _LiveBadge(atEdge: false, onGoLive: onGoLive),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  parts.join(' · '),
                  key: const ValueKey('twitch-from-start-position'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: KColors.onArt, fontSize: 15),
                ),
              ),
              TwitchGoLiveButton(onPressed: onGoLive),
            ],
          ),
        );
      },
    );
  }
}

/// «Смотреть с начала эфира» in progress: the VOD's proxy session and the
/// live proxy's telemetry, polled to find the moment to switch back.
class TwitchFromStart {
  TwitchFromStart({
    required this.session,
    required this.telemetry,
    required this.liveTelemetry,
    required this.video,
    required this.started,
  });

  /// The core proxy in front of the VOD variant.
  final TwitchLiveSession session;
  final LiveTelemetry telemetry;

  /// The live proxy's telemetry (its DVR window).
  final LiveTelemetry liveTelemetry;
  final TwitchVideo video;

  /// When the stream started: the VOD's 0.
  final DateTime started;

  /// The VOD's playhead as a program date-time.
  final ValueNotifier<DateTime?> playhead = ValueNotifier(null);

  /// The last live report.
  final ValueNotifier<LiveReport?> live = ValueNotifier(null);

  void close() {
    unawaited(telemetry.close());
    unawaited(liveTelemetry.close());
    session.close();
    // The bar may still listen during this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      playhead.dispose();
      live.dispose();
    });
  }
}

/// "Реклама · 0:15" while the playhead is in an ad break, OSD or not.
class _AdBadgeLayer extends StatelessWidget {
  const _AdBadgeLayer({required this.state});

  final TwitchPlayerScreenState state;

  @override
  Widget build(BuildContext context) {
    final c = state._controller;
    if (c == null) return const SizedBox.shrink();
    final l = context.l10n;
    return IgnorePointer(
      child: ValueListenableBuilder<LiveStatus>(
        valueListenable: c.status,
        builder: (context, s, _) {
          final ad = s.ad;
          if (ad == null) return const SizedBox.shrink();
          final left = ad.remaining;
          return SafeArea(
            child: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                key: const ValueKey('twitch-ad-badge'),
                padding: const EdgeInsets.fromLTRB(16, 72, 16, 16),
                child: ArtMark(
                  urgent: true,
                  child: Text(
                    left == null
                        ? l.twitchPlayerAdBadge
                        : l.twitchPlayerAd(_clock(left)),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Only the sound plays: the picture of who speaks stands for the video.
class _AudioOnlyNote extends StatelessWidget {
  const _AudioOnlyNote({required this.login});

  final String? login;

  @override
  Widget build(BuildContext context) {
    final twitch = Services.of(context).twitch;
    return IgnorePointer(
      child: Center(
        child: Column(
          key: const ValueKey('twitch-audio-only'),
          mainAxisSize: MainAxisSize.min,
          children: [
            if (login case final who? when who.isNotEmpty)
              TwitchAvatar(channel: twitch.channelOf(who), size: 112)
            else
              Icon(
                Icons.headphones_rounded,
                color: KColors.onArt.withValues(alpha: .6),
                size: 64,
              ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                context.l10n.twitchPlayerAudioOnlyNote,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(color: KColors.onArt.withValues(alpha: .8)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The stream is being opened: who it is, in the ring that runs.
class _Opening extends StatelessWidget {
  const _Opening({required this.login, required this.lamp});

  final String? login;

  /// The frame Twitch keeps of the stream: the page is lit by it before the
  /// first picture comes.
  final String? lamp;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final who = login ?? '';
    final channel = who.isEmpty
        ? null
        : Services.of(context).twitch.channelOf(who);
    const side = 124.0;
    return Stack(
      key: const ValueKey('twitch-player-loading'),
      children: [
        // From above, as the picture will be: not a wash over all of it.
        if (lamp case final url?)
          Positioned(
            left: 0,
            right: 0,
            top: -MediaQuery.sizeOf(context).height * .3,
            height: MediaQuery.sizeOf(context).height * .5,
            child: ArtRoomSource(
              backdropUrl: url,
              posterUrl: null,
              seed: 'live-$who',
              child: const SizedBox.expand(),
            ),
          ),
        Center(
          child: Semantics(
            label: l.twitchWaiting,
            child: SizedBox.square(
              dimension: side,
              child: PaMoonRing(
                busy: true,
                inset: 4,
                scale: side / 44,
                child: channel == null
                    ? null
                    : Center(
                        child: TwitchAvatar(channel: channel, size: side - 26),
                      ),
              ),
            ),
          ),
        ),
        const _WayBack(),
      ],
    );
  }
}

/// «Back» over a page of the player without its own bar.
class _WayBack extends StatelessWidget {
  const _WayBack();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Align(
      alignment: AlignmentDirectional.topStart,
      child: Padding(
        padding: EdgeInsets.all(KDensity.of(context).isPhone ? 12 : 24),
        child: GlassBackButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
    ),
  );
}

/// The stream did not come: the page of who it was, in the light of the
/// channel's own picture, with a way on (DSN-054). Off air the way is the
/// channel and its last broadcast; after a failure it is one more try.
class _Failed extends StatefulWidget {
  const _Failed({
    required this.error,
    required this.target,
    required this.onRetry,
  });

  final Object error;
  final TwitchPlayTarget target;
  final VoidCallback onRetry;

  @override
  State<_Failed> createState() => _FailedState();
}

class _FailedState extends State<_Failed> {
  bool _asked = false;

  /// The last broadcast of a channel that is off air.
  TwitchVideo? _last;

  bool get _offline {
    final e = widget.error;
    return e is TwitchNativeError && e.offline && widget.target.isLive;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    final login = widget.target.login ?? '';
    if (login.isNotEmpty && _offline) unawaited(_findLast(login));
  }

  Future<void> _findLast(String login) async {
    final twitch = Services.read(context).twitch;
    try {
      final page = await twitch.channelPage(twitch.channelOf(login));
      if (mounted) setState(() => _last = page.vods.firstOrNull);
    } catch (e) {
      debugPrint('Twitch last broadcast: $e');
    }
  }

  /// Closes the player and goes on from the page under it.
  void _leave(void Function(BuildContext context) to) {
    final nav = Navigator.of(context);
    nav.pop();
    to(nav.context);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final target = widget.target;
    final twitch = Services.of(context).twitch;
    final e = widget.error;
    final offline = _offline;
    final embed =
        !offline &&
        twitch.embedPlayer != null &&
        (e is! TwitchNativeError || e.fallsBackToEmbed);
    final login = target.login ?? '';
    final channel = login.isEmpty ? null : twitch.channelOf(login);
    final said = offline
        ? l.twitchPlayerOffline(channel?.displayName ?? '')
        : l.twitchPlayerFailed;
    final retry = KButton(
      key: const ValueKey('twitch-player-retry'),
      autofocus: channel == null || !offline,
      primary: channel == null || !offline,
      lens: channel != null && !offline,
      expand: channel != null && !offline && d.isCompact(context),
      tall: true,
      icon: Icons.refresh_rounded,
      onPressed: widget.onRetry,
      label: l.twitchPlayerRetry,
    );
    final useEmbed = KButton(
      key: const ValueKey('twitch-player-use-embed'),
      tall: true,
      onPressed: () {
        final open = twitch.embedPlayer!;
        _leave((context) => unawaited(open(context, target)));
      },
      label: l.twitchPlayerUseEmbed,
    );
    return LayoutBuilder(
      builder: (context, box) {
        // The mini window, or nobody to show: the words and one button.
        if (channel == null || box.maxHeight < 300 || box.maxWidth < 300) {
          return Stack(
            children: [
              Center(
                key: const ValueKey('twitch-player-failed'),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 18,
                    children: [
                      if (box.maxHeight >= 480) const PaCrescent(size: 110),
                      Text(
                        said,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        alignment: WrapAlignment.center,
                        children: [retry, if (embed) useEmbed],
                      ),
                    ],
                  ),
                ),
              ),
              if (box.maxHeight >= 300) const _WayBack(),
            ],
          );
        }
        final compact = d.isCompact(context);
        void toChannel() =>
            _leave((context) => openTwitchChannel(context, channel));
        final banner = channel.bannerUrl;
        final poster = banner == null ? channel.avatarUrl : null;
        final last = _last;
        return Stack(
          fit: StackFit.expand,
          children: [
            SingleChildScrollView(
              key: const ValueKey('twitch-player-failed'),
              child: StreamHero(
                picture: banner,
                poster: poster,
                bare: banner == null && poster == null,
                seed: 'banner-$login',
                height: box.maxHeight,
                top: 88,
                bottom: d.isTv ? 44 : (compact ? 36 : 56),
                centred: compact,
                // Nothing plays here: the picture is only its light.
                veil: offline ? .5 : .34,
                words: ChannelWords(
                  channel: channel,
                  line: Text(
                    said,
                    textAlign: compact ? TextAlign.center : TextAlign.start,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(color: textOnHero),
                  ),
                ),
                actions: DetailActionRow(
                  primary: offline
                      ? KButton(
                          key: const ValueKey('twitch-player-channel'),
                          autofocus: true,
                          primary: true,
                          lens: true,
                          expand: compact,
                          icon: Icons.person_outline_rounded,
                          label: l.twitchStreamOpenChannel,
                          onPressed: toChannel,
                        )
                      : retry,
                  secondary: [
                    if (last != null)
                      KButton(
                        key: const ValueKey('twitch-player-last'),
                        tall: true,
                        icon: last.subOnly
                            ? Icons.lock_outline_rounded
                            : Icons.play_arrow_rounded,
                        label: l.twitchChannelLastStream,
                        onPressed: () => _leave(
                          (context) =>
                              unawaited(playTwitchVideo(context, last)),
                        ),
                      ),
                    if (offline && !compact) retry,
                    if (embed) useEmbed,
                  ],
                  round: [
                    if (offline && compact)
                      DetailRoundButton(
                        key: const ValueKey('twitch-player-retry'),
                        icon: Icons.refresh_rounded,
                        label: l.twitchPlayerRetry,
                        onPressed: widget.onRetry,
                      ),
                    if (!offline)
                      DetailRoundButton(
                        key: const ValueKey('twitch-player-channel'),
                        icon: Icons.person_outline_rounded,
                        label: l.twitchStreamOpenChannel,
                        onPressed: toChannel,
                      ),
                    DetailRoundButton(
                      key: const ValueKey('twitch-open-on-twitch'),
                      icon: Icons.open_in_new_rounded,
                      label: l.twitchOpenOnTwitch,
                      onPressed: () => showOpenOnTwitch(context, target.url),
                    ),
                  ],
                ),
              ),
            ),
            const _WayBack(),
          ],
        );
      },
    );
  }
}

/// TWI-051: a quick swipe down over the player (a phone) minimizes it, as
/// in the Twitch app. The player reads a vertical swipe as brightness or
/// volume as well: what the swipe changed is put back.
class _SwipeDownToMinimize extends StatefulWidget {
  const _SwipeDownToMinimize({required this.state, required this.child});

  final TwitchPlayerScreenState state;
  final Widget child;

  @override
  State<_SwipeDownToMinimize> createState() => _SwipeDownToMinimizeState();
}

class _SwipeDownToMinimizeState extends State<_SwipeDownToMinimize> {
  int? _pointer;
  Offset _start = Offset.zero;
  Duration _startTime = Duration.zero;
  double? _brightness;
  double? _volume;

  void _down(PointerDownEvent e) {
    if (_pointer != null || e.kind != PointerDeviceKind.touch) {
      _pointer = null;
      return;
    }
    _pointer = e.pointer;
    _start = e.position;
    _startTime = e.timeStamp;
    final player = widget.state._playerKey.currentState;
    _brightness = player?.brightness.value;
    _volume = widget.state.engine?.state.value.volume;
  }

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    final d = e.position - _start;
    final height = context.size?.height ?? 600;
    final quick = e.timeStamp - _startTime < const Duration(milliseconds: 700);
    if (!quick || d.dy < math.max(96.0, height * 0.18)) return;
    if (d.dy < d.dx.abs() * 2) return;
    final player = widget.state._playerKey.currentState;
    final b = _brightness, v = _volume;
    if (player != null && b != null) player.setBrightness(b);
    if (player != null && v != null) player.setVolume(v);
    widget.state.widget.onMinimize?.call();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerUp: _up,
    onPointerCancel: (_) => _pointer = null,
    child: widget.child,
  );
}
