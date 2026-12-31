// SPDX-License-Identifier: MPL-2.0
//
// Clips play inside the app (TWI-036): Twitch's official clip embed
// (`clips.twitch.tv/embed`) in an iframe on a small page of ours, in the
// same web views as the live and VOD embed (TWI-005, TWI-029, ADR-0144):
// `webview_flutter` on Android, iOS and macOS, WebView2 on Windows,
// WebKitGTK on Linux. Like the player embed, the page is loaded with the
// project's HTTPS domain as its base URL, which Twitch checks against the
// `parent` parameter; nothing is fetched from that domain. Store and full
// builds play clips the same way: no GQL request is made for a clip
// (native clip playback through a signed-config hash is left for later,
// see the TWI-036 PR). Without a web view runtime the clip opens on Twitch
// (a QR code on a TV).
//
// BUG-065: WebKitGTK plays the embed through GStreamer, often without an
// H.264 decoder on a fresh Linux (Twitch's «Error #4000»). Full builds
// whose config allows native Twitch playback play clips in our player
// (clip_native_player.dart), the embed only as the fallback. On WebKitGTK
// a missing decoder (the app's plugin lookup or the page's `canPlayType`)
// shows what to install and «Открыть на Twitch» instead of the error.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show paBackIcon;

import '../../../integration/player.dart' show SystemPip;
import '../../../l10n/l10n.dart';
import '../../../platform/form_factor.dart';
import '../../../services/app_services.dart';
import '../../../services/external_links.dart';
import '../../../widgets/focusable.dart';
import '../../../widgets/k_waiting.dart';
import '../../../widgets/thing_row.dart' show RowButton;
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_embed.dart';
import '../../../twitch/twitch_models.dart';
import '../../../twitch/twitch_service.dart';
import '../../../twitch/webkit_codecs.dart';
import '../../../widgets/error_boundary.dart';
import '../../../widgets/settings_tiles.dart' show copyLink;
import '../../video_opening.dart';
import '../twitch_embed_desktop.dart' show twitchEmbedCovered;
import '../twitch_embed_screen.dart'
    show
        TwitchEmbedSurface,
        TwitchEmbedSurfaceFactory,
        twitchEmbedEngine,
        twitchEmbedSurfaceFor;
import '../twitch_widgets.dart'
    show compactCount, formatLength, showOpenOnTwitch;
import 'clip_native_player.dart';

/// A clip slug as Twitch makes them: letters, digits, `-` and `_`.
final _slug = RegExp(r'^[A-Za-z0-9_-]{1,100}$');

/// The clip embed URL of [slug] for the page served under [parent].
Uri twitchClipEmbedUrl(String slug, {String parent = twitchEmbedParent}) =>
    Uri.https('clips.twitch.tv', '/embed', {
      'clip': slug,
      'parent': parent,
      'autoplay': 'true',
      'muted': 'false',
    });

/// The page of a clip: Twitch's clip embed filling the web view. The
/// iframe's `load` tells the screen the clip is there.
String twitchClipHtml(String slug, {String parent = twitchEmbedParent}) {
  if (!_slug.hasMatch(slug)) {
    throw ArgumentError.value(slug, 'slug', 'not a Twitch clip id');
  }
  // The URL is built from a checked slug and our own domain; `&` is
  // escaped for the attribute.
  final src = twitchClipEmbedUrl(
    slug,
    parent: parent,
  ).toString().replaceAll('&', '&amp;');
  return _clipPage.replaceFirst('/*SRC*/', src);
}

const _clipPage = r'''<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}
iframe{border:0;width:100%;height:100%;display:block}</style></head>
<body><iframe id="clip" src="/*SRC*/" allowfullscreen
 allow="autoplay; fullscreen" scrolling="no"></iframe>
<script>
(function () {
  function post(m) {
    var s = JSON.stringify(m);
    try {
      if (window.KinoluneEmbed) KinoluneEmbed.postMessage(s);
      else if (window.chrome && chrome.webview) chrome.webview.postMessage(s);
    } catch (e) {}
  }
  document.getElementById('clip').addEventListener('load', function () {
    post({event: 'ready'});
  });
  // BUG-065: the embed plays MP4 (H.264); without a decoder in the web
  // view Twitch shows «Error #4000». The iframe is another origin, so ask
  // the web view here.
  try {
    var v = document.createElement('video');
    var h264 = !!(v.canPlayType &&
        v.canPlayType('video/mp4; codecs="avc1.4D401F, mp4a.40.2"'));
    post({event: 'codecs', h264: h264});
  } catch (e) {}
})();
</script></body></html>''';

/// Tests replace the web view (null: the platform's).
@visibleForTesting
TwitchEmbedSurfaceFactory? debugTwitchClipSurface;

/// Whether a `codecs` message of the clip page says the web view has no
/// H.264 decoder; null for any other message.
bool? clipPageLacksH264(String raw) {
  try {
    final m = jsonDecode(raw);
    if (m is Map && m['event'] == 'codecs' && m['h264'] is bool) {
      return !(m['h264'] as bool);
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// Plays [clip] in the app: the native player where the config allows it
/// (BUG-065), else the clip embed; without a web view runtime offers it on
/// Twitch with what to install.
Future<void> playTwitchClip(BuildContext context, TwitchClip clip) async {
  // UI-076: before anything is waited for.
  VideoOpening.drop(forVideo: true);
  final twitch = Services.read(context).twitch;
  final clips = twitch.clipSource;
  if (clips != null &&
      twitch.playRoute == TwitchPlayRoute.native &&
      _slug.hasMatch(clip.slug)) {
    Services.read(context).music.pause();
    final navigator = Navigator.of(context, rootNavigator: true);
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (context) => ErrorBoundary(
          name: 'twitch-clip-native', // l10n-ignore
          child: TwitchClipNativeScreen(
            clip: clip,
            source: clips,
            onEmbed: () => unawaited(_playEmbed(context, clip, replace: true)),
          ),
        ),
      ),
    );
    return;
  }
  if (!context.mounted) return;
  await _playEmbed(context, clip);
}

/// The clip embed of TWI-036; [replace]: instead of the screen on top.
Future<void> _playEmbed(
  BuildContext context,
  TwitchClip clip, {
  bool replace = false,
}) async {
  final twitch = Services.read(context).twitch;
  final l = context.l10n;
  final navigator = Navigator.of(context, rootNavigator: true);
  // The embed player is registered exactly where a web view runtime is
  // (TWI-005, TWI-029): the same check for clips.
  // The Linux runner keeps a single web view: over a live embed (the
  // «Клип готов» card of TWI-040) the clip would take it away.
  final busy =
      twitchEmbedEngine == TwitchEmbedEngine.webKitGtk &&
      twitchEmbedCovered.value > 0;
  final canEmbed =
      twitch.embedPlayer != null &&
      !busy &&
      _slug.hasMatch(clip.slug) &&
      (debugTwitchClipSurface != null || twitchEmbedEngine != null);
  if (!canEmbed) {
    final message = switch (twitch.embedMissing) {
      TwitchEmbedMissing.webView2 => l.twitchEmbedNeedsWebView2,
      TwitchEmbedMissing.webKitGtk => l.twitchEmbedNeedsWebKit,
      null => null,
    };
    if (replace) navigator.pop();
    await showOpenOnTwitch(navigator.context, clip.url, message: message);
    return;
  }
  // BUG-065: WebKitGTK without an H.264 decoder cannot play it.
  final missing =
      twitchEmbedEngine == TwitchEmbedEngine.webKitGtk &&
      await webKitH264Available() == false;
  final route = MaterialPageRoute<void>(
    builder: (_) => ErrorBoundary(
      name: 'twitch-clip', // l10n-ignore
      child: TwitchClipScreen(
        clip: clip,
        surface: debugTwitchClipSurface,
        codecsMissing: missing,
      ),
    ),
  );
  if (replace) {
    await navigator.pushReplacement(route);
  } else {
    await navigator.push(route);
  }
}

/// The clip over the whole window: a bar with the title, «Скопировать
/// ссылку» and «Открыть на Twitch», the embed below (Twitch: nothing may
/// cover it, at least 400×300; a phone shows it landscape).
class TwitchClipScreen extends StatefulWidget {
  const TwitchClipScreen({
    super.key,
    required this.clip,
    this.surface,
    this.codecsMissing = false,
    this.installCommand,
  });

  final TwitchClip clip;

  /// null: the web view of this platform.
  final TwitchEmbedSurfaceFactory? surface;

  /// BUG-065: the web view has no H.264 decoder: the message instead of
  /// the embed (no web view is made).
  final bool codecsMissing;

  /// The command that installs the decoder; null: this system's
  /// ([systemGstreamerInstallCommand]).
  final String? installCommand;

  @override
  State<TwitchClipScreen> createState() => _TwitchClipScreenState();
}

class _TwitchClipScreenState extends State<TwitchClipScreen> {
  TwitchEmbedSurface? _surface;
  var _ready = false;
  var _phone = false;
  late var _codecsMissing = widget.codecsMissing;

  @override
  void initState() {
    super.initState();
    SystemPip.instance.dismissals.addListener(_onWindowClosed);
    if (!_codecsMissing) {
      final factory =
          widget.surface ?? twitchEmbedSurfaceFor(twitchEmbedEngine!);
      _surface = factory(
        html: twitchClipHtml(widget.clip.slug),
        baseUrl: twitchEmbedBaseUrl(),
        onMessage: _onMessage,
        onExternalLink: (url) => unawaited(openExternalLink(url)),
        onBack: _back,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _phone = FormFactorScope.of(context) == FormFactor.phone;
      if (_phone) {
        unawaited(
          SystemChrome.setPreferredOrientations(const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]),
        );
      }
    });
  }

  void _onMessage(String raw) {
    if (clipPageLacksH264(raw) == true && mounted && !_codecsMissing) {
      debugPrint('Twitch clip: the web view has no H.264 decoder');
      setState(() => _codecsMissing = true);
      // The web view goes: it would only show Twitch's error.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _surface?.dispose();
        _surface = null;
      });
      return;
    }
    final e = TwitchEmbedEvent.parse(raw);
    if (e?.kind == TwitchEmbedEventKind.ready && mounted && !_ready) {
      setState(() => _ready = true);
    }
  }

  /// BUG-263: a Mac's window was closed and the app stays. Twitch's clip
  /// frame has no pause: it goes at once, the screen with the next frame.
  void _onWindowClosed() {
    final surface = _surface;
    if (surface != null) {
      unawaited(
        surface.runJavaScript(
          "document.getElementById('clip').remove();", // l10n-ignore
        ),
      );
    }
    _back();
  }

  void _back() {
    if (mounted) unawaited(Navigator.of(context).maybePop());
  }

  @override
  void dispose() {
    SystemPip.instance.dismissals.removeListener(_onWindowClosed);
    if (_phone) unawaited(SystemChrome.setPreferredOrientations(const []));
    _surface?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    final clip = widget.clip;
    final details = [
      compactCount(context, clip.viewCount),
      if (clip.duration > Duration.zero) formatLength(clip.duration),
      if (clip.creatorName case final name?) l.twitchClipBy(name),
    ].join(' · ');
    final onBar = theme.textTheme.titleSmall?.copyWith(color: KColors.onArt);
    return Scaffold(
      key: ValueKey('twitch-clip-player-${clip.slug}'),
      backgroundColor: KColors.sunken,
      body: SafeArea(
        child: Column(
          children: [
            FocusTraversalGroup(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    if (!tv)
                      RowButton(
                        key: const ValueKey('twitch-clip-back'),
                        label: l.commonBack,
                        filled: true,
                        onPressed: _back,
                        icon: paBackIcon,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            clip.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: onBar,
                          ),
                          Text(
                            details,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: KColors.textSecondaryOnArt,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!tv)
                      RowButton(
                        key: const ValueKey('twitch-clip-copy-link'),
                        label: l.twitchCopyLink,
                        onPressed: () => copyLink(context, clip.url),
                        icon: Icons.link_rounded,
                      ),
                    RowButton(
                      key: const ValueKey('twitch-clip-open-on-twitch'),
                      label: l.twitchOpenOnTwitch,
                      autofocus: tv,
                      onPressed: () => showOpenOnTwitch(context, clip.url),
                      icon: Icons.open_in_new_rounded,
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_codecsMissing)
                    TwitchClipCodecNotice(
                      url: clip.url,
                      command:
                          widget.installCommand ??
                          systemGstreamerInstallCommand(),
                    )
                  else if (_surface case final surface?)
                    surface.build(context),
                  if (!_ready && !_codecsMissing)
                    const IgnorePointer(
                      child: Center(
                        key: ValueKey('twitch-clip-loading'),
                        child: KWaiting(size: 48),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// BUG-065: the web view cannot decode the clip (no H.264 decoder for
/// GStreamer): what to install, the command to copy, and the clip on
/// Twitch.
class TwitchClipCodecNotice extends StatelessWidget {
  const TwitchClipCodecNotice({
    super.key,
    required this.url,
    this.title,
    this.command,
  });

  final String url;

  /// null: about a clip; the live embed has its own (BUG-278).
  final String? title;

  /// The install command of this distribution; null: a general hint.
  final String? command;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final command = this.command;
    return Center(
      key: const ValueKey('twitch-clip-codec-missing'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_outlined,
                size: 48,
                color: KColors.onArt,
              ),
              const SizedBox(height: 12),
              Text(
                title ?? l.twitchClipCodecTitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: KColors.onArt,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                command == null
                    ? l.twitchClipCodecBodyNoCommand
                    : l.twitchClipCodecBody,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: KColors.textSecondaryOnArt,
                ),
              ),
              if (command != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: KColors.scrimStrong,
                    borderRadius: BorderRadius.circular(
                      KDensity.of(context).controlRadius,
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          command,
                          key: const ValueKey('twitch-clip-codec-command'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: KColors.onArt,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                      RowButton(
                        key: const ValueKey('twitch-clip-codec-copy'),
                        label: l.twitchClipCodecCopy,
                        icon: Icons.copy_rounded,
                        onPressed: () => unawaited(_copy(context, command)),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              KButton(
                key: const ValueKey('twitch-clip-codec-open'),
                autofocus: true,
                primary: true,
                onPressed: () => showOpenOnTwitch(context, url),
                icon: Icons.open_in_new_rounded,
                label: l.twitchOpenOnTwitch,
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Future<void> _copy(BuildContext context, String text) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final copied = context.l10n.statusCopied;
    await Clipboard.setData(ClipboardData(text: text));
    messenger?.showSnackBar(SnackBar(content: Text(copied)));
  }
}
