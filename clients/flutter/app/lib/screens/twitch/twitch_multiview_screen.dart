// SPDX-License-Identifier: MPL-2.0
//
// Multiview (TWI-022): 2–4 live streams of the favourites and follows at
// once on a desktop or a TV (two on a tablet; a phone gets a hint). The
// layouts, the heard tile and the quality caps are in
// `twitch/twitch_multiview.dart`; this is the screen and the two kinds of
// tiles:
//
// - native (TWI-014, the signed remote config allows it): each tile its
//   own engine behind the loopback live proxy in low-latency mode with
//   catch-up, so every tile stays at the live edge; the others are muted
//   by volume 0;
// - the official embed (TWI-005) where the platform's WebView can show
//   several at once (Android, iOS, macOS): one WebView per tile, nothing
//   drawn over the player (Twitch's rule), the tile bar above it; a window
//   too small for 400×300 per player gets an explanation. Elsewhere the
//   screen explains that the official player shows one stream at a time.
//
// Remote and keyboard: arrows move between tiles, OK makes a tile the
// heard (in "one big" also the big) one, OK on the heard tile opens its
// menu (remove), Back or Esc closes. Mouse: click hears, × removes. The
// chat of the heard stream can sit beside the tiles on a desktop.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMotion, PaSpectralDecoration;
import 'package:pa_player/pa_player.dart';

import '../../achievements/foreign_player.dart';
import '../../features/twitch/chat/chat_model.dart';
import '../../features/twitch/chat/chat_panel.dart';
import '../../l10n/l10n.dart';
import '../../platform/form_factor.dart';
import '../../services/app_services.dart';
import '../../services/external_links.dart';
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_embed.dart' show twitchEmbedBaseUrl;
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_multiview.dart';
import '../../twitch/twitch_native.dart';
import '../../twitch/twitch_service.dart';
import '../../twitch/twitch_watch_remote.dart';
import '../../widgets/error_boundary.dart';
import '../video_opening.dart';
import 'twitch_embed_screen.dart'
    show TwitchEmbedSurfaceFactory, WebViewTwitchSurface, TwitchEmbedSurface;
import '../../features/twitch/chat/chat_view.dart' show ChatOnPage;
import '../../theme/room.dart' show KRoomBackdrop;
import '../../widgets/art_room.dart';
import '../../widgets/focusable.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/k_waiting.dart';
import '../../widgets/k_window.dart';
import '../../widgets/thing_row.dart';
import '../detail_actions.dart';
import 'stream_parts.dart';
import 'twitch_browse.dart' show openTwitchChannel;
import 'twitch_widgets.dart' show TwitchAvatar;
import 'twitch_player_screen.dart'
    show TwitchChatFactory, TwitchEngineFactory, defaultTwitchChat;

// ----- What plays the tiles ------------------------------------------------

final _nativeSources = Expando<TwitchNativeSource>('twitch-multiview');

/// Gives the multiview the native source of TWI-014 (next to
/// `registerTwitchNativePlayer`); `decideTwitchRoute` still decides.
void registerTwitchMultiview(TwitchService twitch, TwitchNativeSource source) =>
    _nativeSources[twitch] = source;

/// The native source registered for [twitch], if any.
TwitchNativeSource? twitchMultiviewSource(TwitchService twitch) =>
    _nativeSources[twitch];

/// The platform's WebView shows several embeds side by side
/// (`webview_flutter` platform views: Android, iOS, macOS).
bool get twitchMultiEmbedSupported =>
    !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

/// Whether and how this device shows a multiview.
enum MultiviewSupport {
  /// Native tiles.
  native,

  /// Official embeds, one WebView per tile.
  embed,

  /// The official player here shows one stream at a time.
  embedUnsupported,

  /// A phone: too small.
  phone,
}

/// A phone smaller than a tablet (shortest side under 600).
bool multiviewIsPhone(FormFactor formFactor, Size screen) =>
    formFactor == FormFactor.phone && screen.shortestSide < 600;

/// Streams at once: two on a tablet, four elsewhere.
int multiviewMaxFor(FormFactor formFactor) =>
    formFactor == FormFactor.phone ? 2 : kMultiviewMax;

MultiviewSupport twitchMultiviewSupport({
  required TwitchPlayRoute route,
  required bool hasNativeSource,
  required FormFactor formFactor,
  required Size screen,
  required bool multiEmbed,
}) {
  if (multiviewIsPhone(formFactor, screen)) return MultiviewSupport.phone;
  if (route == TwitchPlayRoute.native && hasNativeSource) {
    return MultiviewSupport.native;
  }
  if (route == TwitchPlayRoute.embed && multiEmbed) {
    return MultiviewSupport.embed;
  }
  return MultiviewSupport.embedUnsupported;
}

/// Live streams to pick from: favourites and follows on air.
Future<List<TwitchStream>> twitchMultiviewLive(TwitchService twitch) async =>
    (await twitch.home()).live;

/// Opens the multiview: [initial] channels, else a picker over [live]
/// (default: [twitchMultiviewLive]). Explains instead where it cannot run.
/// Tests pass [streams] and [chat]; [multiEmbed] overrides the platform.
Future<void> openTwitchMultiview(
  BuildContext context, {
  List<String> initial = const [],
  List<TwitchStream>? live,
  MultiviewStreamFactory? streams,
  TwitchChatFactory? chat,
  bool? multiEmbed,
}) async {
  final services = Services.read(context);
  final twitch = services.twitch;
  final formFactor = FormFactorScope.of(context);
  final l = context.l10n;
  final source = twitchMultiviewSource(twitch);
  final support = twitchMultiviewSupport(
    route: twitch.playRoute,
    hasNativeSource: source != null,
    formFactor: formFactor,
    screen: MediaQuery.sizeOf(context),
    multiEmbed: multiEmbed ?? twitchMultiEmbedSupported,
  );
  final MultiviewStreamFactory factory;
  if (streams != null &&
      support != MultiviewSupport.phone &&
      support != MultiviewSupport.embedUnsupported) {
    factory = streams;
  } else {
    switch (support) {
      case MultiviewSupport.phone:
        return _explain(context, l.twitchMultiviewPhone);
      case MultiviewSupport.embedUnsupported:
        return _explain(context, l.twitchMultiviewNoEmbed);
      case MultiviewSupport.native:
        factory = nativeMultiviewStreams(
          source!,
          (mode) => _defaultEngine(services, mode),
        );
      case MultiviewSupport.embed:
        factory = embedMultiviewStreams();
    }
  }
  final max = multiviewMaxFor(formFactor);
  var logins = initial.take(max).toList();
  if (logins.isEmpty) {
    final streams = live ?? await twitchMultiviewLive(twitch);
    if (!context.mounted) return;
    logins = await showMultiviewPicker(context, live: streams, max: max);
    if (logins.isEmpty || !context.mounted) return;
  }
  VideoOpening.drop(forVideo: true);
  services.music.pause();
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      // BUG-026: a failure while building is an error screen, not a gray
      // window.
      builder: (_) => ErrorBoundary(
        name: 'twitch-multiview',
        child: TwitchMultiviewScreen(
          logins: logins,
          max: max,
          streams: factory,
          embed: support == MultiviewSupport.embed,
          chat: chat,
          live: live,
        ),
      ),
    ),
  );
}

/// The muted low-quality stream of a card in focus on a TV (TWI-021).
NativeMultiviewStream twitchPreviewStream(
  AppServices services,
  TwitchNativeSource source,
  String login, {
  required String quality,
}) => NativeMultiviewStream(
  login,
  source: source,
  engines: (mode) => _defaultEngine(services, mode),
  muted: true,
  quality: quality,
);

PlayerEngine _defaultEngine(AppServices services, LiveLatencyMode? live) {
  final base = services.playerEngineFactory;
  if (base != null) return base(video: true);
  return MediaKitEngine(
    mpvOptions: {
      ...MediaKitEngine.defaultMpvOptions,
      ...liveMpvOptions(live ?? LiveLatencyMode.lowLatency),
    },
  );
}

Future<void> _explain(BuildContext context, String text) => showKDialog<void>(
  context: context,
  builder: (context) => KWindow(
    key: const ValueKey('twitch-multiview-unavailable'),
    title: context.l10n.twitchMultiviewTitle,
    message: text,
    actions: [
      KButton(
        autofocus: true,
        onPressed: () => Navigator.of(context).pop(),
        label: context.l10n.twitchClose,
      ),
    ],
  ),
);

// ----- Native tiles ----------------------------------------------------------

/// Native tiles over [source]: low latency with catch-up, [engines] makes
/// one engine per tile.
MultiviewStreamFactory nativeMultiviewStreams(
  TwitchNativeSource source,
  TwitchEngineFactory engines,
) =>
    (login, {required muted, required quality}) => NativeMultiviewStream(
      login,
      source: source,
      engines: engines,
      muted: muted,
      quality: quality,
    );

class NativeMultiviewStream implements MultiviewStream {
  NativeMultiviewStream(
    this.login, {
    required this.source,
    required this.engines,
    required bool muted,
    required String quality,
  }) : _silent = muted,
       _preference = quality {
    unawaited(_start());
  }

  final String login;
  final TwitchNativeSource source;
  final TwitchEngineFactory engines;
  final _status = ValueNotifier(MultiviewStreamStatus.loading);
  final _picture = ValueNotifier(false);
  bool _silent;
  String _preference;
  TwitchNativeStream? _stream;
  TwitchQuality? _quality;
  TwitchLiveSession? _session;
  PlayerEngine? _engine;
  LivePlaybackController? _controller;
  var _disposed = false;
  var _jumping = false;

  /// The variant playing now.
  TwitchQuality? get quality => _quality;

  @override
  ValueListenable<MultiviewStreamStatus> get status => _status;

  /// The engine shows frames: until then its picture is a black box.
  ValueListenable<bool> get picture => _picture;

  void _onEngine() {
    final s = _engine?.state.value;
    if (s == null) return;
    if (s.error != null) {
      _picture.value = false;
    } else if (s.playing && s.position > Duration.zero) {
      _picture.value = true;
    }
  }

  Future<void> _start() async {
    try {
      final stream = await source.resolve(TwitchPlayTarget.live(login));
      if (_disposed) return;
      final q = pickQuality(stream, _preference);
      if (q == null) throw const TwitchNativeError('unavailable');
      _stream = stream;
      _quality = q;
      final session = source.startLive(q.url, LiveLatencyMode.lowLatency);
      final engine = engines(LiveLatencyMode.lowLatency);
      _session = session;
      _engine = engine;
      engine.state.addListener(_onEngine);
      await engine.setVolume(_silent ? 0 : 100);
      final controller = LivePlaybackController(
        engine: engine,
        telemetry: session.telemetry(),
        url: session.playlistUrl,
      );
      _controller = controller;
      // No "Go live" button on a tile: far behind, it jumps by itself so
      // the tiles stay at the live edge together.
      controller.status.addListener(() {
        if (controller.status.value.shouldJump && !_jumping) {
          _jumping = true;
          unawaited(controller.goToLive().whenComplete(() => _jumping = false));
        }
      });
      await controller.start();
      if (!_disposed) _status.value = MultiviewStreamStatus.playing;
    } on TwitchNativeError catch (e) {
      debugPrint('Twitch multiview $login: $e');
      if (!_disposed) {
        _status.value = e.offline
            ? MultiviewStreamStatus.offline
            : MultiviewStreamStatus.failed;
      }
    } catch (e) {
      debugPrint('Twitch multiview $login: $e');
      if (!_disposed) _status.value = MultiviewStreamStatus.failed;
    }
  }

  @override
  void setMuted(bool muted) {
    if (muted == _silent) return;
    _silent = muted;
    unawaited(_engine?.setVolume(muted ? 0 : 100));
  }

  @override
  void setQuality(String preference) {
    _preference = preference;
    final stream = _stream;
    final session = _session;
    final engine = _engine;
    if (stream == null || session == null || engine == null) return;
    final q = pickQuality(stream, preference);
    if (q == null || q == _quality) return;
    _quality = q;
    session.setVariant(q.url);
    final controller = _controller;
    unawaited(() async {
      // At the live edge again; during an ad the proxy keeps the playhead.
      if (controller != null && await controller.goToLive()) return;
      await engine.open([session.playlistUrl], autoLoadSubtitles: false);
    }());
  }

  @override
  Widget build(BuildContext context) {
    final engine = _engine;
    return engine == null
        ? const SizedBox.expand()
        : engine.buildVideo(context);
  }

  @override
  void dispose() {
    _disposed = true;
    final controller = _controller;
    final engine = _engine;
    if (controller != null) unawaited(controller.dispose());
    if (engine != null) {
      engine.state.removeListener(_onEngine);
      unawaited(engine.dispose());
    }
    _session?.close();
    _status.dispose();
    _picture.dispose();
  }
}

// ----- Embed tiles -----------------------------------------------------------

/// Official embed tiles, one WebView each ([surface]: tests pass a fake).
MultiviewStreamFactory embedMultiviewStreams({
  TwitchEmbedSurfaceFactory? surface,
}) =>
    (login, {required muted, required quality}) => EmbedMultiviewStream(
      login,
      muted: muted,
      quality: quality,
      surface: surface,
    );

class EmbedMultiviewStream implements MultiviewStream {
  EmbedMultiviewStream(
    this.login, {
    required bool muted,
    required String quality,
    TwitchEmbedSurfaceFactory? surface,
  }) : _muted = muted,
       _maxHeight = multiviewMaxHeight(quality) {
    final factory = surface ?? WebViewTwitchSurface.new;
    _surface = factory(
      html: twitchMultiviewEmbedHtml(
        login,
        muted: muted,
        maxHeight: _maxHeight,
      ),
      baseUrl: twitchEmbedBaseUrl(),
      onMessage: _onMessage,
      onExternalLink: (url) => unawaited(openExternalLink(url)),
    );
  }

  final String login;
  late final TwitchEmbedSurface _surface;
  final _status = ValueNotifier(MultiviewStreamStatus.loading);
  bool _muted;
  int _maxHeight;
  var _disposed = false;

  @override
  ValueListenable<MultiviewStreamStatus> get status => _status;

  void _onMessage(String message) {
    if (_disposed) return;
    String? event;
    try {
      event = (jsonDecode(message) as Map)['event'] as String?;
    } catch (_) {
      return;
    }
    switch (event) {
      case 'ready' || 'play' || 'online':
        _status.value = MultiviewStreamStatus.playing;
      case 'offline':
        _status.value = MultiviewStreamStatus.offline;
      case 'error':
        _status.value = MultiviewStreamStatus.failed;
    }
  }

  @override
  void setMuted(bool muted) {
    if (muted == _muted) return;
    _muted = muted;
    unawaited(_surface.runJavaScript('window.kinolune.setMuted($muted);'));
  }

  @override
  void setQuality(String preference) {
    final h = multiviewMaxHeight(preference);
    if (h == _maxHeight) return;
    _maxHeight = h;
    unawaited(_surface.runJavaScript('window.kinolune.setMaxHeight($h);'));
  }

  @override
  Widget build(BuildContext context) =>
      ForeignPlayerScope(watching: true, child: _surface.build(context));

  @override
  void dispose() {
    _disposed = true;
    _status.dispose();
  }
}

// ----- Picker ----------------------------------------------------------------

/// Picks up to [max] of [live] (minus [exclude]); empty when cancelled.
Future<List<String>> showMultiviewPicker(
  BuildContext context, {
  required List<TwitchStream> live,
  required int max,
  Set<String> exclude = const {},
}) async =>
    await showKDialog<List<String>>(
      context: context,
      builder: (_) => _Picker(
        live: [
          for (final s in live)
            if (!exclude.contains(s.login)) s,
        ],
        max: max,
      ),
    ) ??
    const [];

class _Picker extends StatefulWidget {
  const _Picker({required this.live, required this.max});

  final List<TwitchStream> live;
  final int max;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final _picked = <String>[];

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final full = _picked.length >= widget.max;
    final twitch = Services.read(context).twitch;
    return KWindow(
      key: const ValueKey('twitch-multiview-picker'),
      title: l.twitchMultiviewPickTitle,
      message: widget.live.isEmpty
          ? l.twitchMultiviewPickEmpty
          : '${l.twitchMultiviewCard} ${l.twitchMultiviewPickLimit(widget.max)}',
      maxWidth: 480,
      actions: [
        KButton(
          onPressed: () => Navigator.of(context).pop(const <String>[]),
          label: l.commonCancel,
        ),
        KButton(
          key: const ValueKey('twitch-multiview-pick-done'),
          primary: _picked.isNotEmpty,
          onPressed: _picked.isEmpty
              ? null
              : () => Navigator.of(context).pop(List.of(_picked)),
          label: l.twitchMultiviewWatch,
        ),
      ],
      child: widget.live.isEmpty
          ? null
          : Column(
              children: [
                for (final (i, s) in widget.live.indexed)
                  ThingRow(
                    key: ValueKey('twitch-multiview-pick-${s.login}'),
                    autofocus: i == 0,
                    toggled: _picked.contains(s.login),
                    enabled: !full || _picked.contains(s.login),
                    picture: TwitchAvatar(
                      channel: twitch.channelOf(s.login),
                      size: 44,
                      dim: full && !_picked.contains(s.login),
                    ),
                    title: s.displayName,
                    detail: s.gameName == null || s.gameName!.isEmpty
                        ? s.title
                        : '${s.gameName} · ${s.title}',
                    detailLines: 1,
                    trailing: RowTick(on: _picked.contains(s.login)),
                    onTap: () => setState(() {
                      if (!_picked.remove(s.login)) _picked.add(s.login);
                    }),
                  ),
              ],
            ),
    );
  }
}

// ----- Screen ----------------------------------------------------------------

/// Height of the bar above each embedded tile (name, sound, ×): nothing is
/// drawn over an embedded Twitch player. Our own player has the name on the
/// picture.
const _tileBar = 34.0;

/// Between the tiles.
const _tileGap = 8.0;

/// Width of the chat beside the tiles.
const _chatWidth = 340.0;

class TwitchMultiviewScreen extends StatefulWidget {
  const TwitchMultiviewScreen({
    super.key,
    required this.logins,
    required this.streams,
    this.max = kMultiviewMax,
    this.embed = false,
    this.chat,
    this.live,
  });

  final List<String> logins;
  final MultiviewStreamFactory streams;
  final int max;

  /// Official embeds: each needs 400×300 uncovered.
  final bool embed;

  /// The heard stream's chat; null: [defaultTwitchChat].
  final TwitchChatFactory? chat;

  /// Streams for "Add"; null: [twitchMultiviewLive].
  final List<TwitchStream>? live;

  @override
  State<TwitchMultiviewScreen> createState() => TwitchMultiviewScreenState();
}

/// Public for tests.
class TwitchMultiviewScreenState extends State<TwitchMultiviewScreen> {
  late final MultiviewController controller;
  final Map<String, MultiviewStream> _streams = {};
  final List<FocusNode> _slotFocus = [
    for (var i = 0; i < kMultiviewMax; i++) FocusNode(debugLabel: 'slot $i'),
  ];
  final _toolbarFocus = FocusNode(debugLabel: 'multiview toolbar');
  var _chatOn = false;
  ChatFeed? _chat;
  String? _chatLogin;

  /// The feed a chat panel shows: the panel closes it.
  ChatFeed? _shownChat;

  /// The stream of each tile (tests read it).
  Map<String, MultiviewStream> get streams => Map.unmodifiable(_streams);
  bool get chatOn => _chatOn;
  String? get chatLogin => _chatLogin;

  /// The slot that has the keyboard focus, or null.
  int? get focusedSlot {
    final i = _slotFocus.indexWhere((f) => f.hasFocus);
    return i < 0 ? null : i;
  }

  @override
  void initState() {
    super.initState();
    // BUG-263: a Mac's window was closed and the app stays: nothing is heard
    // until the window is back.
    SystemPip.instance.windowClosed.addListener(_sync);
    controller = MultiviewController(widget.logins, max: widget.max)
      ..addListener(_changed);
    _sync();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _announce();
    });
  }

  void _changed() {
    _sync();
    _announce();
    setState(() {});
  }

  /// TWI-038: the family hears the channel with sound (the phone's chat
  /// follows it); a phone does not announce.
  String? _announced;
  TwitchWatchController? _watch;

  void _announce() {
    final login = controller.audioLogin;
    if (login == _announced) return;
    if (FormFactorScope.of(context) == FormFactor.phone) return;
    final AppServices services;
    try {
      services = Services.read(context);
    } catch (_) {
      return; // No services (a bare widget test).
    }
    final watch = _watch = services.twitchWatch;
    if (login == null) {
      watch.stopWatching(login: _announced);
    } else {
      final channel = services.twitch.channelOf(login);
      watch.startWatching(
        TwitchWatchState(
          login: login,
          userId: channel.userId,
          displayName: channel.displayName,
        ),
      );
    }
    _announced = login;
  }

  /// Starts new tiles, stops removed ones, sets sound and quality caps.
  void _sync() {
    final logins = controller.logins;
    for (final gone in _streams.keys.where((k) => !logins.contains(k))) {
      _streams[gone]?.dispose();
    }
    _streams.removeWhere((k, _) => !logins.contains(k));
    final heard = controller.audioLogin;
    final silent = SystemPip.instance.windowClosed.value;
    for (final login in logins) {
      final muted = login != heard || silent;
      final quality = controller.qualityOf(login);
      final s = _streams[login];
      if (s == null) {
        _streams[login] = widget.streams(login, muted: muted, quality: quality);
      } else {
        s
          ..setMuted(muted)
          ..setQuality(quality);
      }
    }
    if (_chatOn && heard != _chatLogin) _openChat();
  }

  @override
  void dispose() {
    SystemPip.instance.windowClosed.removeListener(_sync);
    final announced = _announced;
    if (announced != null) _watch?.stopWatching(login: announced);
    controller.dispose();
    for (final s in _streams.values) {
      s.dispose();
    }
    for (final f in _slotFocus) {
      f.dispose();
    }
    _toolbarFocus.dispose();
    _dropChat();
    super.dispose();
  }

  /// Forgets the current feed; closes it unless a panel shows it (the
  /// panel closes it when it goes).
  void _dropChat() {
    final feed = _chat;
    if (feed != null && !identical(feed, _shownChat)) feed.close();
    _chat = null;
  }

  void toggleChat() {
    setState(() => _chatOn = !_chatOn);
    if (_chatOn) {
      _openChat();
    } else {
      _dropChat();
      _chatLogin = null;
    }
  }

  void _openChat() {
    final login = controller.audioLogin;
    _chatLogin = login;
    _dropChat();
    if (login == null) return;
    unawaited(() async {
      final feed = await (widget.chat ?? defaultTwitchChat)(context, login);
      if (!mounted || !_chatOn || _chatLogin != login) {
        feed?.close();
        return;
      }
      setState(() => _chat = feed);
    }());
  }

  /// OK / click on the tile [index]: hear it; on the heard tile, its menu.
  Future<void> hear(int index) async {
    if (index != controller.audio) {
      controller.setAudio(index);
      // In "one big" the tile moved to the big slot: focus follows it.
      final slot = controller.slotOf(index);
      if (slot >= 0) _slotFocus[slot].requestFocus();
      return;
    }
    await _tileMenu(controller.logins[index]);
  }

  Future<void> _tileMenu(String login) async {
    final l = context.l10n;
    final name = Services.read(context).twitch.channelOf(login).displayName;
    await showDetailMenu(
      context,
      label: l.commonCardMenuLabel(name),
      sections: [
        DetailMenuSection(title: name, [
          DetailMenuEntry(
            key: const ValueKey('twitch-multiview-open-channel'),
            icon: Icons.person_outline_rounded,
            label: l.twitchStreamOpenChannel,
            onPick: () => openTwitchChannel(
              context,
              Services.read(context).twitch.channelOf(login),
            ),
          ),
          DetailMenuEntry(
            key: const ValueKey('twitch-multiview-remove'),
            icon: Icons.remove_circle_outline_rounded,
            label: l.twitchMultiviewRemove,
            onPick: () => removeStream(login),
          ),
        ]),
      ],
    );
  }

  /// Removes [login]; the last one closes the screen.
  void removeStream(String login) {
    controller.remove(login);
    if (controller.count == 0) {
      unawaited(Navigator.of(context).maybePop());
      return;
    }
    final slot = controller.slotOf(controller.audio);
    if (slot >= 0) _slotFocus[slot].requestFocus();
  }

  /// "Add stream": a picker over the live streams not on the screen.
  Future<void> addStreams() async {
    if (!controller.canAdd) return;
    final twitch = Services.read(context).twitch;
    final live = widget.live ?? await twitchMultiviewLive(twitch);
    if (!mounted) return;
    final picked = await showMultiviewPicker(
      context,
      live: live,
      max: controller.max - controller.count,
      exclude: controller.logins.toSet(),
    );
    picked.forEach(controller.add);
  }

  void _close() => unawaited(Navigator.of(context).maybePop());

  KeyEventResult _onSlotKey(int slot, KeyEvent e, Size area) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    final direction = switch (k) {
      LogicalKeyboardKey.arrowLeft => AxisDirection.left,
      LogicalKeyboardKey.arrowRight => AxisDirection.right,
      LogicalKeyboardKey.arrowUp => AxisDirection.up,
      LogicalKeyboardKey.arrowDown => AxisDirection.down,
      _ => null,
    };
    if (direction != null) {
      final slots = _slots(area);
      final next = multiviewNeighbor(slots, slot, direction);
      if (next != null) {
        _slotFocus[next].requestFocus();
      } else if (direction == AxisDirection.up) {
        _toolbarFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (e is KeyRepeatEvent) return KeyEventResult.ignored;
    if (_okKeys.contains(k)) {
      final tile = controller.slotTiles[slot];
      if (tile == null) {
        unawaited(addStreams());
      } else {
        unawaited(hear(tile));
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _onScreenKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape || k == LogicalKeyboardKey.goBack) {
      _close();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.keyC && _chatAllowed(context)) {
      toggleChat();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool _chatAllowed(BuildContext context) =>
      FormFactorScope.of(context) == FormFactor.desktop &&
      MediaQuery.sizeOf(context).width >= 840 + _chatWidth;

  String _layoutName(BuildContext context, MultiviewLayout layout) {
    final l = context.l10n;
    return switch (layout) {
      MultiviewLayout.pair => l.twitchMultiviewLayoutPair,
      MultiviewLayout.grid => l.twitchMultiviewLayoutGrid,
      MultiviewLayout.focus => l.twitchMultiviewLayoutFocus,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final chatAllowed = _chatAllowed(context);
    final chat = _chat;
    final showChat = _chatOn && chatAllowed;
    return Focus(
      // Hears the keys of the tiles and the bar; never the focus itself,
      // or Down from the bar would land on the whole screen.
      canRequestFocus: false,
      onKeyEvent: _onScreenKey,
      child: Scaffold(
        key: const ValueKey('twitch-multiview'),
        backgroundColor: KColors.sunken,
        // Who is heard lights the room.
        body: KRoomBackdrop(
          base: KColors.bgBase,
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.all(
                FormFactorScope.of(context) == FormFactor.tv ? 20 : _tileGap,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Toolbar(
                    focusNode: _toolbarFocus,
                    title: l.twitchMultiviewTitle,
                    hint: switch (FormFactorScope.of(context)) {
                      FormFactor.phone => l.twitchMultiviewHintTouch,
                      FormFactor.tv => l.twitchMultiviewHintTv,
                      _ => l.twitchMultiviewHint,
                    },
                    onAdd: controller.canAdd ? addStreams : null,
                    layoutLabel:
                        multiviewLayoutsFor(controller.count).length > 1
                        ? _layoutName(context, controller.layout)
                        : null,
                    onLayout: controller.nextLayout,
                    chatLabel: chatAllowed
                        ? (_chatOn
                              ? l.twitchPlayerHideChat
                              : l.twitchPlayerShowChat)
                        : null,
                    onChat: toggleChat,
                    onClose: _close,
                  ),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, box) =>
                                _grid(context, box.biggest),
                          ),
                        ),
                        if (showChat)
                          SizedBox(
                            key: const ValueKey('twitch-multiview-chat'),
                            width: _chatWidth,
                            child: chat == null
                                ? const StreamWaiting()
                                : Builder(
                                    builder: (context) {
                                      _shownChat = chat;
                                      return ChatOnPage(
                                        child: TwitchChatPanel(
                                          key: ValueKey<String?>(_chatLogin),
                                          feed: chat,
                                        ),
                                      );
                                    },
                                  ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The heard one is larger; an embed keeps the size Twitch asks for.
  List<Rect> _slots(Size area) => multiviewSlots(
    controller.layout,
    controller.count,
    area,
    gap: _tileGap,
    heard: widget.embed || controller.count < 2
        ? null
        : controller.slotOf(controller.audio),
  );

  Widget _grid(BuildContext context, Size area) {
    final slots = _slots(area);
    final motion = PaMotion.of(context);
    if (widget.embed &&
        !multiviewFitsEmbed([
          for (final r in slots)
            Rect.fromLTWH(r.left, r.top, r.width, r.height - _tileBar),
        ])) {
      return _Message(
        key: const ValueKey('twitch-multiview-too-small'),
        icon: Icons.aspect_ratio_rounded,
        text: context.l10n.twitchMultiviewTooSmall,
      );
    }
    final tiles = controller.slotTiles;
    final logins = controller.logins;
    final audio = controller.audio;
    final heard = controller.audioLogin;
    final twitch = Services.read(context).twitch;
    return Stack(
      children: [
        // Who is heard lights the page.
        if (heard != null)
          Positioned.fill(
            child: IgnorePointer(
              child: ArtRoomSource(
                backdropUrl: twitch
                    .liveOf(twitch.channelOf(heard))
                    ?.preview(640, 360),
                posterUrl: null,
                seed: 'live-$heard',
                child: const SizedBox.expand(),
              ),
            ),
          ),
        for (final (slot, rect) in slots.indexed)
          AnimatedPositioned.fromRect(
            // A web view is not resized frame by frame.
            duration: widget.embed ? Duration.zero : motion.normal * 1.4,
            curve: motion.emphasized,
            // A tile keeps its player when it moves to another slot.
            key: tiles[slot] == null
                ? ValueKey<int>(slot)
                : ValueKey<String>(logins[tiles[slot]!]),
            rect: rect,
            child: Focus(
              focusNode: _slotFocus[slot],
              autofocus: tiles[slot] == audio,
              onKeyEvent: (_, e) => _onSlotKey(slot, e, area),
              child: tiles[slot] == null
                  ? _FreeSlot(
                      key: ValueKey('twitch-multiview-free-$slot'),
                      focusNode: _slotFocus[slot],
                      onTap: controller.canAdd ? addStreams : null,
                    )
                  : _Tile(
                      key: ValueKey(
                        'twitch-multiview-tile-${logins[tiles[slot]!]}',
                      ),
                      name: Services.read(context).twitch
                          .channelOf(logins[tiles[slot]!])
                          .displayName,
                      stream: _streams[logins[tiles[slot]!]]!,
                      heard: tiles[slot] == audio,
                      over: !widget.embed,
                      focusNode: _slotFocus[slot],
                      onTap: () => unawaited(hear(tiles[slot]!)),
                      onRemove: () => removeStream(logins[tiles[slot]!]),
                    ),
            ),
          ),
      ],
    );
  }
}

final _okKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.gameButtonA,
};

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.focusNode,
    required this.title,
    required this.hint,
    required this.onAdd,
    required this.layoutLabel,
    required this.onLayout,
    required this.chatLabel,
    required this.onChat,
    required this.onClose,
  });

  final FocusNode focusNode;
  final String title;
  final String hint;
  final VoidCallback? onAdd;
  final String? layoutLabel;
  final VoidCallback onLayout;
  final String? chatLabel;
  final VoidCallback onChat;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final tv = KDensity.of(context).isTv;
    final layout = layoutLabel;
    final chat = chatLabel;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          spacing: 8,
          children: [
            // Leaving stands where it does on every page.
            if (!tv)
              RowButton(
                key: const ValueKey('twitch-multiview-close'),
                label: l.twitchClose,
                filled: true,
                onPressed: onClose,
                icon: Icons.arrow_back_rounded,
              ),
            const SizedBox(width: 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.titleMedium,
                  ),
                  Text(
                    hint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.bodySmall?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            KButton(
              key: const ValueKey('twitch-multiview-add'),
              focusNode: focusNode,
              onPressed: onAdd,
              icon: Icons.add_rounded,
              label: l.twitchMultiviewAdd,
            ),
            if (layout != null && box.maxWidth > 620)
              KButton(
                key: const ValueKey('twitch-multiview-layout'),
                onPressed: onLayout,
                icon: Icons.grid_view_rounded,
                label: layout,
              ),
            if (layout != null && box.maxWidth <= 620)
              RowButton(
                key: const ValueKey('twitch-multiview-layout'),
                filled: true,
                onPressed: onLayout,
                icon: Icons.grid_view_rounded,
                label: layout,
              ),
            if (chat != null)
              RowButton(
                key: const ValueKey('twitch-multiview-chat-toggle'),
                filled: true,
                onPressed: onChat,
                icon: Icons.chat_bubble_outline_rounded,
                label: chat,
              ),
            if (tv)
              RowButton(
                key: const ValueKey('twitch-multiview-close'),
                label: l.twitchClose,
                filled: true,
                onPressed: onClose,
                icon: Icons.close_rounded,
              ),
          ],
        ),
      ),
    );
  }
}

/// A stream of the screen: the heard one is lit, the others are a step into
/// the dark; the white line is the focus only (DSN-054).
class _Tile extends StatefulWidget {
  const _Tile({
    super.key,
    required this.name,
    required this.stream,
    required this.heard,
    required this.over,
    required this.focusNode,
    required this.onTap,
    required this.onRemove,
  });

  final String name;
  final MultiviewStream stream;
  final bool heard;

  /// The name stands on the picture; else (an embed) in a bar over it.
  final bool over;
  final FocusNode focusNode;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  State<_Tile> createState() => _TileState();
}

class _TileState extends State<_Tile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final heard = widget.heard, over = widget.over, stream = widget.stream;
    final motion = PaMotion.of(context);
    final radius = BorderRadius.circular(d.cardRadius + 2);
    final sign = Icon(
      heard ? Icons.volume_up_rounded : Icons.volume_off_rounded,
      size: d.isTv ? 18 : 16,
      semanticLabel: heard ? l.twitchMultiviewHeard : l.twitchMultiviewMuted,
      color: KColors.onArt.withValues(alpha: heard ? 1 : .72),
    );
    final name = Text(
      widget.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: KColors.onArt,
        fontWeight: heard ? FontWeight.w600 : FontWeight.w500,
      ),
    );
    final remove = ExcludeFocus(
      child: RowButton(
        key: ValueKey('twitch-multiview-remove-${widget.name}'),
        label: l.twitchMultiviewRemove,
        filled: over,
        onPressed: widget.onRemove,
        icon: Icons.close_rounded,
      ),
    );
    final picture = ValueListenableBuilder<MultiviewStreamStatus>(
      valueListenable: stream.status,
      builder: (context, status, _) => switch (status) {
        MultiviewStreamStatus.playing => stream.build(context),
        MultiviewStreamStatus.loading => Stack(
          fit: StackFit.expand,
          children: [
            // The embed loads inside its WebView: keep it.
            stream.build(context),
            const Center(child: KWaiting(size: 40)),
          ],
        ),
        MultiviewStreamStatus.offline => _Message(
          icon: Icons.sensors_off_outlined,
          text: l.twitchMultiviewOffline,
        ),
        MultiviewStreamStatus.failed => _Message(
          icon: Icons.error_outline_rounded,
          text: l.twitchMultiviewFailed,
        ),
      },
    );
    final body = over
        ? Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: KColors.sunken, child: picture),
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: heard ? 0 : 1,
                  duration: motion.normal,
                  child: ColoredBox(
                    color: KColors.sunken.withValues(alpha: .42),
                  ),
                ),
              ),
              Positioned(
                left: 10,
                bottom: 10,
                right: 10,
                child: Align(
                  alignment: AlignmentDirectional.bottomStart,
                  child: ArtMark(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        sign,
                        const SizedBox(width: 6),
                        Flexible(child: name),
                      ],
                    ),
                  ),
                ),
              ),
              if (_hover) Positioned(top: 6, right: 6, child: remove),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: _tileBar,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    sign,
                    const SizedBox(width: 8),
                    Expanded(child: name),
                    FittedBox(child: remove),
                  ],
                ),
              ),
              Expanded(child: picture),
            ],
          );
    return ListenableBuilder(
      listenable: widget.focusNode,
      builder: (context, child) {
        final focused =
            widget.focusNode.hasFocus && (d.isTv || KFocusLook.of(context));
        return MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: _focusRing(
                context,
                focused,
                over ? d.cardRadius + 2 : 4,
              ),
              child: child,
            ),
          ),
        );
      },
      child: over ? ClipRRect(borderRadius: radius, child: body) : body,
    );
  }
}

/// The one form of the focus: the line of light stands off the tile by a
/// dark gap, in the room between the tiles.
PaSpectralDecoration _focusRing(
  BuildContext context,
  bool focused,
  double radius,
) => PaSpectralDecoration(
  radius: radius,
  light: PaEdgeLight.focus,
  opacity: focused ? 1 : 0,
  gap: 2.5,
  scale: KDensity.of(context).isTv ? 1.25 : 1,
  quiet: PaSpectralDecoration.quietOf(context),
  dark: PaSpectralDecoration.darkOf(context),
);

class _FreeSlot extends StatelessWidget {
  const _FreeSlot({super.key, required this.focusNode, required this.onTap});

  final FocusNode focusNode;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: focusNode,
      builder: (context, _) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          foregroundDecoration: _focusRing(
            context,
            focusNode.hasFocus,
            KDensity.of(context).cardRadius + 2,
          ),
          decoration: BoxDecoration(
            color: KColors.overlay(.06),
            borderRadius: BorderRadius.circular(
              KDensity.of(context).cardRadius + 2,
            ),
          ),
          child: onTap == null
              ? const SizedBox.expand()
              : Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.add_rounded,
                        color: KColors.textPrimary,
                        size: 32,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        l.twitchMultiviewAdd,
                        style: TextStyle(color: KColors.textSecondary),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: KColors.onArt.withValues(alpha: .54), size: 32),
          const SizedBox(height: 8),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: KColors.onArt.withValues(alpha: .8)),
          ),
        ],
      ),
    ),
  );
}
