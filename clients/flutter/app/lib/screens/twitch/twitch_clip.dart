// SPDX-License-Identifier: MPL-2.0
//
// TWI-040: «Клип» on the live players (native and embed; store and full
// builds — it is the official Helix API). The first press asks Twitch for
// `clips:edit` with a new Device Code sign-in (minimal scopes, TWI-002);
// without a sign-in it goes to the sign-in. Twitch makes the clip from the
// last seconds of the stream (`POST /clips`), the core waits until it is
// there (`GET /clips?id=`), then the «Клип готов» card offers «Смотреть»,
// «Скопировать ссылку», «Поделиться» (phones: the system share menu) and
// «Открыть на Twitch» to trim and title it. A channel with clips off keeps
// the button off with the reason. On a TV the button is in the player's
// bar (the OSD menu), on a computer Alt+X makes a clip too (as on
// twitch.tv). VODs have no button: Helix clips only live streams.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../../l10n/l10n.dart';
import '../../platform/form_factor.dart';
import '../../platform/share_text.dart';
import '../../services/app_services.dart';
import '../../services/external_links.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_service.dart';
import '../../widgets/artwork.dart';
import '../../widgets/focusable.dart';
import '../../widgets/k_window.dart';
import '../../widgets/thing_row.dart';
import '../../widgets/settings_tiles.dart' show copyLink;
import 'channel/clip_player.dart' show playTwitchClip;
import 'twitch_embed_desktop.dart' show twitchEmbedCovered;
import 'twitch_play.dart' show showTwitchSignIn;
import 'twitch_widgets.dart' show LinkCode, formatLength, showOpenOnTwitch;
import '../../theme/kinolune_theme.dart';
import '../../widgets/k_overlays.dart';
import '../detail_actions.dart';

/// Alt+X: a clip on a computer, as on twitch.tv.
bool isTwitchClipShortcut(KeyEvent event) =>
    event is KeyDownEvent &&
    event.logicalKey == LogicalKeyboardKey.keyX &&
    HardwareKeyboard.instance.isAltPressed;

/// Hands [url] to the system share menu; false where there is none.
Future<bool> shareTwitchLink(String url) => shareText(url);

/// Runs a dialog over the embed screen: a desktop's native web view lies
/// over Flutter and hides meanwhile (TWI-029, BUG-028).
Future<T> twitchOverEmbed<T>(Future<T> Function() dialog) async {
  twitchEmbedCovered.value++;
  try {
    return await dialog();
  } finally {
    twitchEmbedCovered.value--;
  }
}

/// Makes a clip of [login]'s live stream: sign-in with `clips:edit` when
/// needed, then the «Клип готов» card or a snack bar with the reason.
Future<void> makeTwitchClip(BuildContext context, String login) async {
  final twitch = Services.read(context).twitch;
  if (!twitch.canSignIn ||
      twitch.clipping(login) ||
      twitch.clipsOffReason(login) != null) {
    return;
  }
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  void snack(String text) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> signIn() async {
    final account = await twitchOverEmbed(
      () => showTwitchSignIn(context, clips: true),
    );
    return account != null && context.mounted && twitch.canMakeClips;
  }

  // First press: ask Twitch for clips:edit only now (TWI-002).
  if (!twitch.canMakeClips && !await signIn()) return;
  if (!context.mounted) return;
  snack(l.twitchClipMaking);
  var r = await twitch.makeClip(login);
  if (!context.mounted) return;
  if (r.outcome == TwitchClipOutcome.signInRequired ||
      r.outcome == TwitchClipOutcome.scopeRequired) {
    messenger?.hideCurrentSnackBar();
    if (!await signIn() || !context.mounted) return;
    snack(l.twitchClipMaking);
    r = await twitch.makeClip(login);
    if (!context.mounted) return;
  }
  messenger?.hideCurrentSnackBar();
  final clip = r.clip;
  switch (r.outcome) {
    case TwitchClipOutcome.ready when clip != null:
      await twitchOverEmbed(() => showTwitchClipReady(context, clip));
    case TwitchClipOutcome.disabled:
      snack(l.twitchClipsOff);
    case TwitchClipOutcome.offline:
      snack(l.twitchClipOffline);
    case TwitchClipOutcome.notReady:
      snack(l.twitchClipNotReady);
    case TwitchClipOutcome.rateLimited:
      snack(
        l.twitchClipRateLimited(
          r.retryAfter.inSeconds < 1 ? 30 : r.retryAfter.inSeconds,
        ),
      );
    case TwitchClipOutcome.signInRequired || TwitchClipOutcome.scopeRequired:
      break;
    case _:
      snack(l.twitchClipFailed);
  }
}

/// «Клип» as an entry of the options of a live player: greyed out with the
/// reason where the channel has clips off, «делаем…» while one is made. Null
/// without a Twitch client id (LEGAL-006).
DetailMenuEntry? twitchClipEntry(
  BuildContext context,
  TwitchService twitch,
  String login,
) {
  if (!twitch.canSignIn) return null;
  final l = context.l10n;
  final off = twitch.clipsOffReason(login) != null;
  final busy = twitch.clipping(login);
  return DetailMenuEntry(
    key: const ValueKey('twitch-clip'),
    icon: Icons.movie_creation_outlined,
    label: l.twitchClip,
    note: off
        ? l.twitchClipsOff
        : FormFactorScope.of(context) == FormFactor.desktop
        ? 'Alt+X' // l10n-ignore
        : null,
    enabled: !off && !busy,
    onPick: () => makeTwitchClip(context, login),
  );
}

/// «Клип» on the bar of the embed. Nothing without a Twitch client id (no
/// sign-in possible, LEGAL-006).
class TwitchClipButton extends StatelessWidget {
  const TwitchClipButton({super.key, required this.login});

  final String login;

  @override
  Widget build(BuildContext context) {
    final twitch = Services.of(context).twitch;
    return ListenableBuilder(
      listenable: twitch,
      builder: (context, _) {
        if (!twitch.canSignIn) return const SizedBox.shrink();
        final l = context.l10n;
        final busy = twitch.clipping(login);
        final off = twitch.clipsOffReason(login) != null;
        final desktop = FormFactorScope.of(context) == FormFactor.desktop;
        return DetailRoundButton(
          key: ValueKey(busy ? 'twitch-clip-busy' : 'twitch-clip'),
          icon: Icons.movie_creation_outlined,
          busy: busy,
          label: busy
              ? l.twitchClipMaking
              : off
              ? l.twitchClipsOff
              : desktop
              ? l.twitchClipShortcut
              : l.twitchClipTooltip,
          onPressed: off || busy
              ? null
              : () => unawaited(makeTwitchClip(context, login)),
        );
      },
    );
  }
}

/// The «Клип готов» card: phone, computer and TV.
Future<void> showTwitchClipReady(BuildContext context, TwitchNewClip clip) =>
    showKDialog<void>(
      context: context,
      builder: (_) => TwitchClipReadyCard(clip: clip),
    );

class TwitchClipReadyCard extends StatelessWidget {
  const TwitchClipReadyCard({super.key, required this.clip});

  final TwitchNewClip clip;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final form = FormFactorScope.of(context);
    final tv = form == FormFactor.tv;
    final phone = form == FormFactor.phone;
    final details = [
      if (clip.broadcasterName.isNotEmpty) clip.broadcasterName,
      if (clip.duration > Duration.zero) formatLength(clip.duration),
    ].join(' · ');
    void watch() => playTwitchClip(
      context,
      // TWI-036: the clip plays in the app, like the channel's clips.
      TwitchClip(
        slug: clip.slug,
        title: clip.title,
        viewCount: 0,
        duration: clip.duration,
        thumbnailUrl: clip.thumbnailUrl,
      ),
    );
    Future<void> edit() async {
      if (tv || !await openExternalLink(Uri.parse(clip.editUrl))) {
        if (context.mounted) {
          await showOpenOnTwitch(
            context,
            clip.editUrl,
            message: l.twitchClipEditHint,
          );
        }
      }
    }

    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: KColors.textSecondary,
    );
    // What was cut out, with «Play» on it.
    final picture = KFocusable(
      key: const ValueKey('twitch-clip-watch'),
      autofocus: tv,
      onActivate: watch,
      semanticLabel: l.twitchClipWatch,
      builder: (context, _) => AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Artwork(
              url: clip.thumbnailUrl,
              seed: 'clip-${clip.slug}',
              style: ArtStyle.backdrop,
            ),
            Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: KColors.lens,
                ),
                child: const SizedBox.square(
                  dimension: 56,
                  child: PaMoonRing(
                    greet: true,
                    inset: 4,
                    scale: 56 / 44,
                    child: Icon(
                      Icons.play_arrow_rounded,
                      color: KColors.onArt,
                      size: 30,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return KWindow(
      key: const ValueKey('twitch-clip-ready'),
      maxWidth: tv ? 600 : 440,
      title: l.twitchClipReady,
      message: [
        if (clip.title.isNotEmpty) clip.title,
        if (details.isNotEmpty) details,
      ].join('\n'),

      actions: [
        KButton(
          key: const ValueKey('twitch-clip-close'),
          onPressed: () => Navigator.of(context).pop(),
          label: l.twitchClose,
        ),
        if (tv)
          KButton(
            key: const ValueKey('twitch-clip-edit'),
            onPressed: edit,
            label: l.twitchOpenOnTwitch,
          ),
        KButton(
          key: const ValueKey('twitch-clip-copy'),
          primary: true,
          onPressed: () => copyLink(context, clip.url),
          label: l.twitchCopyLink,
        ),
      ],
      child: tv
          // Lying down: a TV has the width, not the height.
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: picture),
                const SizedBox(width: 24),
                // Nothing to open or share with here: the QR code.
                SizedBox(width: 190, child: LinkCode(url: clip.url, size: 132)),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                picture,
                const SizedBox(height: 12),
                SelectableText(
                  clip.url,
                  key: const ValueKey('twitch-clip-url'),
                  style: quiet,
                ),
                const SizedBox(height: 10),
                if (phone)
                  ThingRow(
                    key: const ValueKey('twitch-clip-share'),
                    picture: const Icon(Icons.ios_share_rounded),
                    title: l.twitchClipShare,
                    onTap: () async {
                      if (!await shareTwitchLink(clip.url) && context.mounted) {
                        await copyLink(context, clip.url);
                      }
                    },
                  ),
                ThingRow(
                  key: const ValueKey('twitch-clip-edit'),
                  picture: const Icon(Icons.content_cut_rounded),
                  title: l.twitchOpenOnTwitch,
                  detail: l.twitchClipEditHint,
                  trailing: const RowChevron(),
                  onTap: edit,
                ),
              ],
            ),
    );
  }
}
