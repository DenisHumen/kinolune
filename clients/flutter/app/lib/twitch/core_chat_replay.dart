// SPDX-License-Identifier: MPL-2.0
//
// The VOD chat replay of the native player over the core (TWI-016, full
// builds): online through GQL when the signed remote config turns
// `twitch.chat_replay` on; the player shows no replay otherwise.

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' as core;

import '../features/twitch/chat/chat_panel.dart' show chatOptions;
import '../flavor.dart';
import '../features/twitch/chat/core_replay_source.dart';
import '../features/twitch/chat/replay_feed.dart';
import '../screens/twitch/twitch_player_screen.dart' show TwitchReplayFactory;
import '../services/app_services.dart';
import 'core_twitch_backend.dart';
import 'twitch_archive.dart' show TwitchSavedFile;

/// The viewer's chat options: animations, third-party emotes.
Future<core.CoreChatOptions?> _options(BuildContext context) async {
  final services = Services.read(context);
  var thirdParty = true;
  try {
    thirdParty =
        (await services.twitchChatSettings.ensureLoaded()).thirdPartyEmotes;
  } catch (e) {
    debugPrint('Twitch chat settings: $e');
  }
  if (!context.mounted) return null;
  return chatOptions(
    context,
    animate:
        !services.twitchChatPauseAnimations.value &&
        !MediaQuery.disableAnimationsOf(context),
    thirdPartyEmotes: thirdParty,
  );
}

/// The chat of a saved stream from its chat file (TWI-028): the one the
/// library registered, else a TwitchDownloader or our own chat file
/// beside the video. Offline: nothing is asked from Twitch. Null without
/// a chat file, in store builds or when the file cannot be read.
Future<ReplayChatFeed?> openSavedChatReplay(
  BuildContext context,
  TwitchSavedFile file,
) async {
  if (!AppFlavor.twitchNative) return null;
  final path = file.chatPath ?? core.findChatReplayFile(mediaPath: file.path);
  if (path == null) return null;
  final options = await _options(context);
  if (options == null) return null;
  try {
    final replay = await core.CoreChatReplay.openFile(
      path: path,
      options: options,
    );
    return ReplayChatFeed(CoreReplaySource(replay, channel: file.channel));
  } on core.CoreChatError catch (e) {
    debugPrint('Saved Twitch chat $path: ${e.code}');
    return null;
  }
}

/// Opens the chat replay of a VOD target with [config]'s decision.
TwitchReplayFactory coreTwitchReplay(core.CoreRemoteConfig config) =>
    (context, target) async {
      final videoId = target.videoId;
      if (videoId == null) return null;
      final services = Services.read(context);
      final options = await _options(context);
      if (options == null || !context.mounted) return null;
      final login = target.login ?? '';
      final backend = services.twitch.backend;
      final source = CoreReplaySource.online(
        config,
        videoId: videoId,
        channel: login,
        channelId: login.isEmpty
            ? null
            : services.twitch.channelOf(login).userId,
        options: options,
        twitch: backend is CoreTwitchBackend ? backend.coreTwitch : null,
      );
      return source == null ? null : ReplayChatFeed(source);
    };
