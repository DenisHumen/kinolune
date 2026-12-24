// SPDX-License-Identifier: MPL-2.0
//
// BUG-065: a clip in our player (full builds whose config allows native
// Twitch playback). The core resolves the clip's MP4 files through GQL
// (`TwitchClipSource`), the remembered Twitch quality picks one, a
// loopback proxy reads it and `PlayerScreen` plays it with seeking and a
// quality choice. When the core says the embed may still play the clip
// (no clip query hash in the config, a stale hash, integrity), the clip
// embed of TWI-036 takes this screen's place.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_services.dart';
import '../../../services/preferences.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_clip_native.dart';
import '../../../twitch/twitch_models.dart';
import '../../../twitch/twitch_native.dart';
import '../../../widgets/dialog_option.dart';
import '../twitch_player_screen.dart' show qualityLabel;
import '../twitch_widgets.dart' show showOpenOnTwitch;
import '../../../widgets/k_overlays.dart';

/// The clip [clip] in the native player over [source]. [onEmbed]: the
/// clip embed replaces this screen (the core said it may play the clip).
class TwitchClipNativeScreen extends StatefulWidget {
  const TwitchClipNativeScreen({
    super.key,
    required this.clip,
    required this.source,
    required this.onEmbed,
    this.engineFactory,
  });

  final TwitchClip clip;
  final TwitchClipSource source;
  final VoidCallback onEmbed;

  /// Tests replace the engine (null: the app's).
  final PlayerEngineFactory? engineFactory;

  @override
  State<TwitchClipNativeScreen> createState() => TwitchClipNativeScreenState();
}

/// Public for tests.
class TwitchClipNativeScreenState extends State<TwitchClipNativeScreen> {
  TwitchNativeStream? _stream;
  TwitchQuality? _quality;
  TwitchClipSession? _session;
  Object? _error;

  /// Bumped on a quality change: a new player starts at the old position.
  int _generation = 0;
  Duration _resumeAt = Duration.zero;
  PlayerEngine? _engine;

  AppServices get _services => Services.read(context);

  /// The quality playing now.
  TwitchQuality? get quality => _quality;

  /// What the player opens (the proxy's URL), for tests.
  String? get playingUrl => _session?.url;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  Future<void> _start() async {
    try {
      final stream = await widget.source.resolveClip(widget.clip.slug);
      final pref = await _services.preferences.read(Preferences.twitchQuality);
      if (!mounted) return;
      final q = pickClipQuality(stream, pref);
      if (q == null) throw const TwitchNativeError('unavailable');
      final session = widget.source.openClip(q.url);
      if (!mounted) {
        session.close();
        return;
      }
      setState(() {
        _stream = stream;
        _quality = q;
        _session = session;
        _error = null;
      });
    } catch (e) {
      debugPrint('Twitch clip native playback: $e');
      if (!mounted) return;
      if (e is TwitchNativeError && e.fallsBackToEmbed) {
        widget.onEmbed();
        return;
      }
      setState(() => _error = e);
    }
  }

  /// Another quality (remembered for Twitch as a whole).
  Future<void> setQuality(TwitchQuality q) async {
    if (q == _quality) return;
    final TwitchClipSession next;
    try {
      next = widget.source.openClip(q.url);
    } catch (e) {
      debugPrint('Twitch clip quality: $e');
      return;
    }
    _resumeAt = _engine?.state.value.position ?? Duration.zero;
    _session?.close();
    setState(() {
      _quality = q;
      _session = next;
      _generation++;
    });
    await _services.preferences.write(
      Preferences.twitchQuality,
      qualityPreference(q),
    );
  }

  Future<void> _chooseQuality(BuildContext context) async {
    final stream = _stream;
    if (stream == null) return;
    final l = context.l10n;
    final picked = await showKDialog<TwitchQuality>(
      context: context,
      builder: (context) => SimpleDialog(
        key: const ValueKey('twitch-clip-quality-dialog'),
        title: Text(l.twitchPlayerQuality),
        children: [
          for (final q in stream.qualities)
            DialogOption(
              key: ValueKey('twitch-clip-quality-${q.id}'),
              onPressed: () => Navigator.pop(context, q),
              child: Row(
                children: [
                  Icon(
                    q == _quality
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(qualityLabel(l, q))),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null) await setQuality(picked);
  }

  @override
  void dispose() {
    _session?.close();
    super.dispose();
  }

  PlayerEngine _createEngine() {
    final base = widget.engineFactory ?? _services.playerEngineFactory;
    final engine = base != null
        ? base(video: true)
        : MediaKitEngine.create(video: true);
    _engine = engine;
    return engine;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final clip = widget.clip;
    final session = _session;
    final q = _quality;
    final Widget body;
    if (_error != null) {
      body = _ClipFailed(
        message: l.twitchClipPlayFailed,
        onRetry: () {
          setState(() => _error = null);
          unawaited(_start());
        },
        onOpen: () => showOpenOnTwitch(context, clip.url),
      );
    } else if (session == null || q == null) {
      body = const Center(
        key: ValueKey('twitch-clip-native-loading'),
        child: CircularProgressIndicator(),
      );
    } else {
      body = PlayerScreen(
        key: ValueKey('twitch-clip-native-player-$_generation'),
        request: PlayRequest(
          uri: session.url,
          title: clip.title,
          durationMs: clip.duration > Duration.zero
              ? clip.duration.inMilliseconds
              : null,
          startPositionMs: _resumeAt.inMilliseconds,
          artist: clip.creatorName,
          artworkUri: clip.thumbnailUrl,
        ),
        engineFactory: ({bool video = true}) => _createEngine(),
        onProgress: (_, _) {},
        continuousPlayback: false,
        seekStep: Duration(seconds: _services.skipSeconds.value),
        sleepTimer: _services.sleepTimer,
        sleepEndOfItem: false,
        osdActions: (context) => [
          if ((_stream?.qualities.length ?? 0) > 1)
            TextButton.icon(
              key: const ValueKey('twitch-clip-quality'),
              style: TextButton.styleFrom(foregroundColor: KColors.onArt),
              onPressed: () => _chooseQuality(context),
              icon: const Icon(Icons.high_quality_rounded),
              label: Text(qualityLabel(l, q)),
            ),
          IconButton(
            key: const ValueKey('twitch-clip-native-open-on-twitch'),
            color: KColors.onArt,
            tooltip: l.twitchOpenOnTwitch,
            icon: const Icon(Icons.open_in_new),
            onPressed: () => showOpenOnTwitch(context, clip.url),
          ),
        ],
      );
    }
    return Scaffold(
      key: ValueKey('twitch-clip-native-${clip.slug}'),
      backgroundColor: KColors.sunken,
      body: body,
    );
  }
}

class _ClipFailed extends StatelessWidget {
  const _ClipFailed({
    required this.message,
    required this.onRetry,
    required this.onOpen,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SafeArea(
      child: Stack(
        children: [
          Align(
            alignment: Alignment.topLeft,
            child: IconButton(
              key: const ValueKey('twitch-clip-native-back'),
              tooltip: l.commonBack,
              color: KColors.onArt,
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const BackButtonIcon(),
            ),
          ),
          Center(
            key: const ValueKey('twitch-clip-native-failed'),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(color: KColors.onArt),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton(
                        key: const ValueKey('twitch-clip-native-retry'),
                        autofocus: true,
                        onPressed: onRetry,
                        child: Text(l.twitchPlayerRetry),
                      ),
                      OutlinedButton(
                        key: const ValueKey('twitch-clip-native-open'),
                        onPressed: onOpen,
                        child: Text(l.twitchOpenOnTwitch),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
