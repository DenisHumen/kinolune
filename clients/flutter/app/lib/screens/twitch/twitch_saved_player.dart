// SPDX-License-Identifier: MPL-2.0
//
// TWI-028 (full builds): a saved stream plays as one thing, offline — the
// video file, its chat from the saved chat file (TwitchDownloader JSON or
// our `.chat.json.gz`) in sync with the video, its chapters on the
// scrubber and in the chapter strip, the cover for the system's media
// session. Nothing here asks Twitch: the stream plays the same after its
// VOD is gone from Twitch, and an imported TwitchDownloader archive plays
// the same way.
//
// The chat is the replay panel of the Twitch player (TWI-016) over a
// [ReplayChatFeed] that follows the player's position: seeks redraw it,
// pauses stop it, ±1 s delay buttons. «Далее» goes to the next part of a
// playthrough (TWI-026) and the chat and chapters follow it.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../../features/twitch/chat/replay_feed.dart';
import '../../features/twitch/chat/replay_panel.dart';
import '../../flavor.dart';
import '../../l10n/l10n.dart';
import '../../platform/form_factor.dart';
import '../../services/app_services.dart';
import '../../features/twitch/chat/chat_view.dart' show ChatOnPage;
import '../../theme/kinolune_theme.dart' show KColors;
import '../../theme/room.dart' show KRoomBackdrop;
import '../../tv_mode/quick_menu/quick_menu.dart' show quickMenuOverFilm;
import '../../widgets/art_room.dart';
import '../detail_actions.dart';
import '../../twitch/core_chat_replay.dart' show openSavedChatReplay;
import '../../twitch/twitch_archive.dart';
import '../../twitch/twitch_native.dart' show playbackChapters;
import 'twitch_player_screen.dart'
    show
        ChatShade,
        TwitchChatLayout,
        TwitchChatResizeHandle,
        kTwitchChatMaxWidth,
        kTwitchChatMinWidth,
        readTwitchChatWidth,
        saveTwitchChatWidth,
        twitchChatLayout,
        twitchFold,
        twitchSideChatWidth,
        twitchTvChatWidth;
import 'twitch_widgets.dart' show TwitchChapterStrip;

/// Opens the chat of a saved file; null: it has none.
typedef TwitchSavedChatFactory = Future<ReplayChatFeed?> Function(
  BuildContext context,
  TwitchSavedFile file,
);

/// The next saved file to play after the current one.
class TwitchSavedNext {
  const TwitchSavedNext({
    required this.file,
    required this.request,
    required this.onProgress,
    this.loadNext,
  });

  final TwitchSavedFile file;
  final PlayRequest request;
  final ProgressCallback onProgress;
  final Future<TwitchSavedNext?> Function()? loadNext;
}

/// The request of a saved file: its chapters for the scrubber (the
/// engine's own from the file when the library has none), its cover.
PlayRequest savedFileRequest(
  TwitchSavedFile f, {
  required String title,
  int startPositionMs = 0,
}) => PlayRequest(
  uri: f.path,
  title: title,
  itemId: f.progressKey,
  durationMs: f.duration?.inMilliseconds,
  startPositionMs: startPositionMs,
  artist: f.channel,
  artworkUri: f.thumbnailPath,
  chapters: f.chapterList.isEmpty ? null : playbackChapters(f.chapterList),
);

class TwitchSavedPlayerScreen extends StatefulWidget {
  const TwitchSavedPlayerScreen({
    super.key,
    required this.file,
    required this.request,
    required this.onProgress,
    this.loadNext,
    this.chat,
    this.engineFactory,
  });

  final TwitchSavedFile file;
  final PlayRequest request;
  final ProgressCallback onProgress;
  final Future<TwitchSavedNext?> Function()? loadNext;

  /// The chat of a file; default: the saved chat file over the core.
  final TwitchSavedChatFactory? chat;
  final PlayerEngineFactory? engineFactory;

  @override
  State<TwitchSavedPlayerScreen> createState() =>
      TwitchSavedPlayerScreenState();
}

/// Public for tests.
class TwitchSavedPlayerScreenState extends State<TwitchSavedPlayerScreen> {
  final GlobalKey<PlayerScreenState> _playerKey = GlobalKey();
  final GlobalKey _chatKey = GlobalKey(debugLabel: 'twitch-saved-chat');
  final GlobalKey _videoKey = GlobalKey(debugLabel: 'twitch-saved-video');

  late TwitchSavedFile _file = widget.file;
  ReplayChatFeed? _chat;
  PlayerEngine? _engine;
  bool? _chatOn;
  double? _chatWidth;

  /// Whether the chat is on screen in the last layout.
  bool _chatShown = true;

  /// Bumped on every file change: a chat opened for an older file is
  /// dropped.
  int _generation = 0;

  /// The file playing now.
  TwitchSavedFile get file => _file;

  /// Its chat, when it has one and it is open.
  ReplayChatFeed? get chat => _chat;

  AppServices get _services => Services.read(context);

  // UI-065: no interface sounds while this video plays.
  final _quietSounds = UiSounds.instance.holdQuiet();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_openChat());
      unawaited(_loadChatWidth());
    });
  }

  Future<void> _loadChatWidth() async {
    final w = await readTwitchChatWidth(_services);
    if (mounted && w != null) setState(() => _chatWidth = w);
  }

  Future<void> _openChat() async {
    final generation = ++_generation;
    final old = _chat;
    if (old != null) {
      setState(() => _chat = null);
      old.close();
    }
    // A constant false in store builds: no replay code (ADR-0041).
    if (!AppFlavor.twitchNative) return;
    ReplayChatFeed? feed;
    try {
      feed = await (widget.chat ?? openSavedChatReplay)(context, _file);
    } catch (e) {
      debugPrint('Saved Twitch chat: $e');
    }
    if (!mounted || generation != _generation) {
      feed?.close();
      return;
    }
    if (feed == null) return;
    setState(() => _chat = feed);
    _onEngineState();
  }

  /// [next] started playing: its chat and chapters replace the old ones.
  void _activate(TwitchSavedFile next) {
    if (next.assetId == _file.assetId) return;
    setState(() => _file = next);
    unawaited(_openChat());
  }

  PlayerEngine _createEngine({bool video = true}) {
    final factory =
        widget.engineFactory ??
        _services.playerEngineFactory ??
        MediaKitEngine.create;
    final engine = factory(video: video);
    _engine = engine;
    engine.state.addListener(_onEngineState);
    return engine;
  }

  void _onEngineState() {
    final e = _engine;
    if (e == null) return;
    _chat?.update(e.state.value.position);
  }

  Future<UpNextItem?> Function()? _next(
    Future<TwitchSavedNext?> Function()? load,
  ) => load == null
      ? null
      : () async {
          final n = await load();
          if (n == null) return null;
          return UpNextItem(
            request: n.request,
            onProgress: (pos, dur) {
              // The first position of the next file: it plays now.
              if (mounted) _activate(n.file);
              n.onProgress(pos, dur);
            },
            loadNext: _next(n.loadNext),
            episode: false,
          );
        };

  void toggleChat() => setState(() => _chatOn = !_chatShown);

  void seekTo(Duration position) => _playerKey.currentState?.seekTo(position);

  void _setChatWidth(double width, {bool save = false}) {
    final w = width.clamp(kTwitchChatMinWidth, kTwitchChatMaxWidth).toDouble();
    if (w != _chatWidth) setState(() => _chatWidth = w);
    if (save) unawaited(saveTwitchChatWidth(_services, w));
  }

  @override
  void dispose() {
    _quietSounds();
    _generation++;
    try {
      _engine?.state.removeListener(_onEngineState);
    } catch (_) {
      // The engine is disposed already.
    }
    _chat?.close();
    super.dispose();
  }

  List<Widget> _osdActions(BuildContext context) {
    final l = context.l10n;
    if (_chat == null) return const [];
    final on = _chatShown;
    return [
      OnGlass(
        child: DetailRoundButton(
          key: const ValueKey('twitch-saved-chat-toggle'),
          label: on ? l.twitchPlayerHideChat : l.twitchPlayerShowChat,
          icon: Icons.chat_bubble_outline_rounded,
          selectedIcon: Icons.chat_bubble_rounded,
          selected: on,
          onPressed: toggleChat,
        ),
      ),
    ];
  }

  List<Widget> _tvActions(BuildContext context, TvChoose choose) => [
    if (_chat != null)
      choose(
        const ValueKey('twitch-saved-chat-toggle'),
        (_chatOn ?? true)
            ? Icons.chat_bubble_rounded
            : Icons.chat_bubble_outline_rounded,
        context.l10n.twitchChatUxTabChat,
        toggleChat,
        active: (_chatOn ?? true),
      ),
  ];

  Widget _player(BuildContext context) {
    final services = _services;
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    return PlayerScreen(
      loudness: Services.read(context).loudness,
      key: _playerKey,
      request: widget.request,
      onProgress: widget.onProgress,
      loadNext: _next(widget.loadNext),
      engineFactory: _createEngine,
      continuousPlayback: services.continuousPlayback.value,
      subtitleSettings: services.subtitleSettings,
      subtitleLanguages: services.subtitleLanguages,
      seekStep: Duration(seconds: services.skipSeconds.value),
      speeds: const [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3],
      osdActions: tv ? null : _osdActions,
      // DSN-072: the panel of a film.
      tvLayout: tv,
      onQuickMenu: quickMenuOverFilm(context),
      tvActions: tv ? _tvActions : null,
      sleepTimer: services.sleepTimer,
      arrowChapters: tv && _file.chapterList.length > 1,
      timelineHeader: _file.chapterList.length < 2
          ? null
          : (context, s) => TwitchChapterStrip(
              key: const ValueKey('twitch-saved-chapters'),
              chapters: _file.chapterList,
              duration: s.duration,
              position: s.position,
              onSeek: seekTo,
              height: tv ? 40 : 30,
            ),
    );
  }

  /// The page of a route of its own: without it the words of the chat had the
  /// yellow lines of a text that belongs nowhere.
  @override
  Widget build(BuildContext context) =>
      Scaffold(backgroundColor: KColors.sunken, body: _page(context));

  Widget _page(BuildContext context) {
    // The cover of the saved stream lights its chat.
    final video = KeyedSubtree(
      key: _videoKey,
      child: ArtRoomSource(
        backdropUrl: _file.thumbnailPath,
        posterUrl: null,
        seed: 'stream-${_file.assetId}',
        child: ColoredBox(color: KColors.sunken, child: _player(context)),
      ),
    );
    final feed = _chat;
    if (feed == null) {
      return Stack(fit: StackFit.expand, children: [video]);
    }
    final f = FormFactorScope.of(context);
    final chat = KeyedSubtree(
      key: _chatKey,
      child: ChatOnPage(
        key: ObjectKey(feed),
        child: TwitchReplayChatPanel(
          key: const ValueKey('twitch-saved-chat'),
          feed: feed,
        ),
      ),
    );
    return KRoomBackdrop(
      base: KColors.bgBase,
      child: LayoutBuilder(
        builder: (context, c) {
          var layout = twitchChatLayout(
            size: c.biggest,
            formFactor: f,
            chatOn: _chatOn ?? true,
            theater: false,
          );
          // Over the video only when asked: it would hide the controls.
          if (layout == TwitchChatLayout.overlay && _chatOn == null) {
            layout = TwitchChatLayout.none;
          }
          _chatShown = layout != TwitchChatLayout.none;
          // UI-080: half open, the film and the chat lie on two sides of the
          // fold.
          final fold = twitchFold(context, c.biggest);
          switch (layout) {
            case TwitchChatLayout.none:
              // Hidden, not removed: it keeps its lines.
              return Stack(
                fit: StackFit.expand,
                children: [
                  video,
                  Offstage(child: chat),
                ],
              );
            case TwitchChatLayout.below:
              return Column(
                children: [
                  SafeArea(
                    bottom: false,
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
                  if (book)
                    SizedBox(width: fold.bounds.width)
                  else if (!tv)
                    TwitchChatResizeHandle(
                      onDrag: (dx) => _setChatWidth((_chatWidth ?? width) - dx),
                      onEnd: () =>
                          _setChatWidth(_chatWidth ?? width, save: true),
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
                    key: const ValueKey('twitch-saved-chat-overlay'),
                    top: 0,
                    right: 0,
                    bottom: 0,
                    width: width + ChatShade.feather,
                    child: ChatShade(child: chat),
                  ),
                ],
              );
          }
        },
      ),
    );
  }
}
