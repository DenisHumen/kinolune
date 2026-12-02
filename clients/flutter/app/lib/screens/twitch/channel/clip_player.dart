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

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../platform/form_factor.dart';
import '../../../services/app_services.dart';
import '../../../services/external_links.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_embed.dart';
import '../../../twitch/twitch_models.dart';
import '../../../twitch/twitch_service.dart';
import '../../../widgets/error_boundary.dart';
import '../../../widgets/settings_tiles.dart' show copyLink;
import '../twitch_embed_desktop.dart' show twitchEmbedCovered;
import '../twitch_embed_screen.dart'
    show
        TwitchEmbedSurface,
        TwitchEmbedSurfaceFactory,
        twitchEmbedEngine,
        twitchEmbedSurfaceFor;
import '../twitch_widgets.dart' show compactCount, formatLength, showOpenOnTwitch;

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
})();
</script></body></html>''';

/// Tests replace the web view (null: the platform's).
@visibleForTesting
TwitchEmbedSurfaceFactory? debugTwitchClipSurface;

/// Plays [clip] in the app; without a web view runtime offers it on
/// Twitch with what to install.
Future<void> playTwitchClip(BuildContext context, TwitchClip clip) async {
  final twitch = Services.read(context).twitch;
  final l = context.l10n;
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
    await showOpenOnTwitch(context, clip.url, message: message);
    return;
  }
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      builder: (_) => ErrorBoundary(
        name: 'twitch-clip', // l10n-ignore
        child: TwitchClipScreen(clip: clip, surface: debugTwitchClipSurface),
      ),
    ),
  );
}

/// The clip over the whole window: a bar with the title, «Скопировать
/// ссылку» and «Открыть на Twitch», the embed below (Twitch: nothing may
/// cover it, at least 400×300; a phone shows it landscape).
class TwitchClipScreen extends StatefulWidget {
  const TwitchClipScreen({super.key, required this.clip, this.surface});

  final TwitchClip clip;

  /// null: the web view of this platform.
  final TwitchEmbedSurfaceFactory? surface;

  @override
  State<TwitchClipScreen> createState() => _TwitchClipScreenState();
}

class _TwitchClipScreenState extends State<TwitchClipScreen> {
  late final TwitchEmbedSurface _surface;
  var _ready = false;
  var _phone = false;

  @override
  void initState() {
    super.initState();
    final factory =
        widget.surface ?? twitchEmbedSurfaceFor(twitchEmbedEngine!);
    _surface = factory(
      html: twitchClipHtml(widget.clip.slug),
      baseUrl: twitchEmbedBaseUrl(),
      onMessage: _onMessage,
      onExternalLink: (url) => unawaited(openExternalLink(url)),
      onBack: _back,
    );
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
    final e = TwitchEmbedEvent.parse(raw);
    if (e?.kind == TwitchEmbedEventKind.ready && mounted && !_ready) {
      setState(() => _ready = true);
    }
  }

  void _back() {
    if (mounted) unawaited(Navigator.of(context).maybePop());
  }

  @override
  void dispose() {
    if (_phone) unawaited(SystemChrome.setPreferredOrientations(const []));
    _surface.dispose();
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
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  children: [
                    if (!tv)
                      IconButton(
                        key: const ValueKey('twitch-clip-back'),
                        tooltip: l.commonBack,
                        color: KColors.onArt,
                        onPressed: _back,
                        icon: const Icon(Icons.arrow_back),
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
                      IconButton(
                        key: const ValueKey('twitch-clip-copy-link'),
                        tooltip: l.twitchCopyLink,
                        color: KColors.onArt,
                        onPressed: () => copyLink(context, clip.url),
                        icon: const Icon(Icons.link),
                      ),
                    IconButton(
                      key: const ValueKey('twitch-clip-open-on-twitch'),
                      tooltip: l.twitchOpenOnTwitch,
                      color: KColors.onArt,
                      autofocus: tv,
                      onPressed: () => showOpenOnTwitch(context, clip.url),
                      icon: const Icon(Icons.open_in_new),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _surface.build(context),
                  if (!_ready)
                    const IgnorePointer(
                      child: Center(
                        key: ValueKey('twitch-clip-loading'),
                        child: CircularProgressIndicator(),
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
