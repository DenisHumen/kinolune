// SPDX-License-Identifier: MPL-2.0
//
// Playing from the "Streams" section (TWI-013) by the TWI-004 decision:
// full builds with the signed config's permission play natively (player
// UI: TWI-014), store builds and a switched-off flag use the official
// embed (TWI-005), and without either player we offer "Open on Twitch".
// Sub-only VODs always go to Twitch (research 06 §2.4). Also the Device
// Code Flow sign-in dialog.
//
// TWI-015: a VOD first looks for its file (twitch_source_pick.dart): on
// this device, then in the home network (own server first); only without
// one it plays online. Either way it starts at the newest position of the
// VOD or of its linked recording.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart' show TwitchSourceRoute;
import 'package:pa_player/pa_player.dart';

import '../../config.dart';
import '../../features/twitch/chat/chat_panel.dart';
import '../../integration/library.dart' show Progress;
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../twitch/twitch_archive.dart' show TwitchSavedFile;
import '../../twitch/twitch_backend.dart';
import '../../twitch/twitch_models.dart';
import '../../twitch/twitch_service.dart';
import '../../twitch/twitch_skip_chatting.dart';
import '../../twitch/twitch_source_pick.dart';
import '../../twitch/twitch_watch_host.dart' show twitchSignInLinkKind;
import '../../widgets/qr_code.dart';
import '../../widgets/waiting.dart' show WaitingQr;
import '../playback.dart' show ProgressWriter;
import 'channel/channel_links.dart' show channelLinkToPhone;
import '../video_opening.dart';
import 'twitch_archive_library_view.dart' show playArchiveFile;
import 'twitch_widgets.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/focusable.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/k_waiting.dart';
import '../../widgets/k_window.dart';

/// How long a stream opened right after start waits for the player
/// registrations (BUG-061); then the route is decided with what is there.
const twitchPlayersWait = Duration(seconds: 5);

/// [clear] is asked just before a player opens (BUG-272): it closes what
/// plays now. False: the stream is not wanted any more.
Future<void> playTwitch(
  BuildContext context,
  TwitchPlayTarget asked, {
  Future<bool> Function()? clear,
}) async {
  var target = asked;
  final services = Services.read(context);
  final twitch = services.twitch;
  // UI-076: the stream may wait for its player: a film pressed before it
  // must not open meanwhile.
  VideoOpening.drop(forVideo: true);
  if (target.videoId case final id?) {
    final plan = await planTwitchPlayback(
      library: services.library,
      availability: services.availability,
      key: twitchVodKey(id),
      startAt: target.startAt,
      exact: target.exact,
      now: services.clock(),
    );
    if (!context.mounted) return;
    if (plan != null && plan.source.isFile) {
      return playTwitchFile(
        context,
        plan,
        title: target.title ?? '',
        exact: target.exact,
        clear: clear,
      );
    }
    if (plan != null && plan.resumed) {
      target = TwitchPlayTarget.vod(
        id,
        login: target.login,
        title: target.title,
        chapters: target.chapters,
        startAt: Duration(milliseconds: plan.startMs),
      );
    }
  }
  // BUG-061: a link of the cold start (a `kinolune://twitch/…` argument, a
  // "live now" notification) comes before the embed has checked its
  // runtime: the route is decided once that check is over.
  if (!twitch.playersSettled) {
    await twitch.whenPlayersSettled.timeout(
      twitchPlayersWait,
      onTimeout: () => debugPrint('Twitch players not ready in time'),
    );
    if (!context.mounted) return;
  }
  final l = context.l10n;
  final route = twitch.playRoute;
  if (route != TwitchPlayRoute.openOnTwitch) {
    if (clear != null && !await clear() || !context.mounted) return;
  }
  switch (route) {
    case TwitchPlayRoute.native:
      await twitch.nativePlayer!(context, target);
    case TwitchPlayRoute.embed:
      await twitch.embedPlayer!(context, target);
    case TwitchPlayRoute.openOnTwitch:
      // TWI-029: a desktop without its web view runtime says what to
      // install to watch inside the app.
      final message = switch (twitch.embedMissing) {
        TwitchEmbedMissing.webView2 => l.twitchEmbedNeedsWebView2,
        TwitchEmbedMissing.webKitGtk => l.twitchEmbedNeedsWebKit,
        null => l.twitchPlayerLater,
      };
      await showOpenOnTwitch(context, target.url, message: message);
  }
}

/// The progress key of VOD [videoId], online and as a file alike.
String twitchVodKey(String videoId) => 'twitch:vod:$videoId'; // l10n-ignore

/// Plays the file of [plan] (TWI-015) from [TwitchPlayPlan.startMs]: a
/// saved stream of this device's archive in its own player (chat,
/// chapters), any other file — a VOD downloaded on the server, a share in
/// the home network — in the player, with its position saved under
/// [TwitchPlaySource.playKey]. [exact]: not from where the file was left.
/// [clear]: as in [playTwitch].
Future<void> playTwitchFile(
  BuildContext context,
  TwitchPlayPlan plan, {
  required String title,
  bool exact = false,
  Future<bool> Function()? clear,
}) async {
  final services = Services.read(context);
  final source = plan.source;
  final uri = source.uri!;
  VideoOpening.drop(forVideo: true);
  final archive = services.visibleArchive;
  TwitchSavedFile? saved;
  if (archive != null && source.route == TwitchSourceRoute.device) {
    try {
      saved = (await archive.saved()).where((f) => f.path == uri).firstOrNull;
    } catch (e) {
      debugPrint('Twitch archive files: $e');
    }
  }
  if (!context.mounted) return;
  if (saved != null) {
    return playArchiveFile(
      context,
      saved,
      startAt: exact ? Duration(milliseconds: plan.startMs) : null,
      progress: Progress(
        itemId: source.playKey,
        positionMs: plan.startMs,
        durationMs: saved.duration?.inMilliseconds ?? 0,
        updatedAt: services.clock(),
      ),
      clear: clear,
    );
  }
  if (clear != null && !await clear() || !context.mounted) return;
  final writer = ProgressWriter(services.keepsPlace);
  services.music.pause();
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PlayerScreen(
        loudness: Services.read(context).loudness,
        request: PlayRequest(
          uri: uri,
          title: title,
          itemId: source.playKey,
          startPositionMs: plan.startMs,
        ),
        onProgress: (pos, dur) {
          if (pos <= 0 || dur <= 0) return;
          writer.add(
            Progress(
              itemId: source.playKey,
              positionMs: pos,
              durationMs: dur,
              updatedAt: services.clock(),
            ),
          );
        },
        engineFactory: services.playerEngineFactory,
        subtitleSettings: services.subtitleSettings,
        subtitleLanguages: services.subtitleLanguages,
        seekStep: Duration(seconds: services.skipSeconds.value),
      ),
    ),
  );
  services.twitch.progressChanged();
}

/// The live chat of [login] (TWI-012): anonymous, read-only; the demo
/// build shows the made-up chat.
Future<void> openTwitchChat(BuildContext context, String login) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TwitchChatPage(
          channel: login,
          demoRate: AppConfig.demo ? 20 : null,
        ),
      ),
    );

/// Plays [video] from where it was left. Opened from a game's category
/// ([gameId]) and not started yet, a playthrough part starts where that
/// game does (TWI-027), not at the talk before it.
Future<void> playTwitchVideo(
  BuildContext context,
  TwitchVideo video, {
  String? gameId,
}) {
  final twitch = Services.read(context).twitch;
  final route = twitch.routeFor(subOnly: video.subOnly);
  if (video.subOnly && route == TwitchPlayRoute.openOnTwitch) {
    return showOpenOnTwitch(
      context,
      video.url,
      message: context.l10n.twitchSubOnlyMessage,
    );
  }
  // DSN-033: Home's Continue card keeps its title, channel and thumbnail.
  unawaited(twitch.rememberVod(video));
  return playTwitch(
    context,
    TwitchPlayTarget.vod(
      video.id,
      login: video.login,
      title: video.title,
      chapters: video.chapters,
      startAt: video.progress != null
          ? Duration(milliseconds: video.progress!.positionMs)
          : gameId == null
          ? null
          : gameStartIn(video.chapters, gameId),
    ),
  );
}

/// Device Code Flow: the code, a QR code of the activation page, polling
/// until the user confirms. Returns the account or null.
/// With [chat] the sign-in also asks to send chat messages (TWI-024),
/// with [clips] to make clips (TWI-040).
Future<TwitchAccount?> showTwitchSignIn(
  BuildContext context, {
  bool chat = false,
  bool clips = false,
}) => showKDialog<TwitchAccount>(
  context: context,
  builder: (_) => _SignInDialog(chat: chat, clips: clips),
);

class _SignInDialog extends StatefulWidget {
  const _SignInDialog({this.chat = false, this.clips = false});

  final bool chat;
  final bool clips;

  @override
  State<_SignInDialog> createState() => _SignInDialogState();
}

class _SignInDialogState extends State<_SignInDialog> {
  TwitchDeviceLogin? _login;
  bool _failed = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    final twitch = Services.read(context).twitch;
    try {
      final login = await twitch.startLogin(
        chat: widget.chat,
        clips: widget.clips,
      );
      if (!mounted) return;
      setState(() => _login = login);
      _timer = Timer.periodic(login.interval, (_) => _poll());
    } on TwitchUnavailable {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _poll() async {
    final twitch = Services.read(context).twitch;
    try {
      final account = await twitch.pollLogin();
      if (account != null && mounted) {
        _timer?.cancel();
        Navigator.of(context).pop(account);
      }
    } on TwitchUnavailable {
      _timer?.cancel();
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final login = _login;
    return KWindow(
      key: const ValueKey('twitch-sign-in'),
      title: l.twitchSignIn,
      message: _failed
          ? l.twitchSignInFailed
          : login == null
          ? null
          : l.twitchSignInSteps('twitch.tv/activate'), // l10n-ignore
      actions: [
        // TWI-021: the activation page, code included, on the family's
        // phones: no typing on the TV.
        if (login != null && !_failed)
          if (channelLinkToPhone case final send?)
            KButton(
              key: const ValueKey('twitch-sign-in-phone'),
              icon: Icons.phone_iphone_rounded,
              onPressed: () async {
                final sent = await send(
                  login.verificationUri,
                  kind: twitchSignInLinkKind,
                );
                if (!context.mounted) return;
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  SnackBar(
                    content: Text(
                      sent ? l.twitchSignInSentToPhone : l.twitchLinkNotSent,
                    ),
                  ),
                );
              },
              label: l.twitchSignInWithPhone,
            ),
        KButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          label: l.twitchClose,
        ),
      ],
      child: _failed
          ? null
          : login == null
          ? WaitingQr(size: 160, style: theme.textTheme.displaySmall)
          : Column(
              children: [
                if (widget.clips) ...[
                  Text(
                    l.twitchSignInClipsNote,
                    key: const ValueKey('twitch-sign-in-clips-note'),
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                ],
                // To be read off a TV and typed on a phone.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SelectableText(
                    login.userCode,
                    key: const ValueKey('twitch-user-code'),
                    style: theme.textTheme.displaySmall?.copyWith(
                      letterSpacing: 5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                QrCodeView(data: login.verificationUri, size: 160, opens: true),
                const SizedBox(height: 18),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const KWaiting(size: 20),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        l.twitchSignInWaiting,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: KColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}
