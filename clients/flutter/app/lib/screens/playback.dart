// SPDX-License-Identifier: MPL-2.0

import '../widgets/local_pictures.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' as player show Artwork;

import '../cast/cast_play.dart';
import '../cast/cast_ui.dart';
import '../features/music/music_handoff_ui.dart';
import '../features/music/music_queue_store.dart' show coverSeedOf;
import '../integration/android_player.dart';
import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../library/watch_recorder.dart';
import '../offline/offline_downloads.dart' show OfflineState;
import '../platform/form_factor.dart';
import '../services/app_services.dart';
import '../services/server_quality.dart';
import '../sources/jellyfin_link.dart';
import '../sources/server_family.dart' show isFamilyItem;
import '../subtitles/online_subtitles.dart';
import '../shell/film_route.dart';
import '../sync/handoff_ui.dart';
import '../trakt/trakt_link.dart';
import '../widgets/availability_status.dart';
import '../widgets/watched_art.dart';
import '../widgets/format.dart';
import 'away_offer.dart';
import 'disc_menu.dart';
import 'family_sources_sheet.dart' show playFamilyTitle;
import 'library_lists_ui.dart';
import 'music/player_covers.dart' show PlayingRoom;
import 'music/playlist_io.dart' show saveQueueAsPlaylist;
import 'outside_library.dart';
import 'playback_media3.dart';
import 'playback_skip.dart';
import 'playback_trickplay.dart';
import 'routes.dart' show openItem;
import 'video_opening.dart';
import '../tv_mode/gamepad_input.dart' show gamepadDrives;
import '../tv_mode/quick_menu/quick_menu.dart' show quickMenuOverFilm;
import '../tv_mode/tv_input_signal.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart' show KButton;
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/reach_art.dart';

/// Opens the fullscreen player (pa_player) on the root navigator and saves
/// progress to the library (PLAY-005, SYNC-014: every second, on pause,
/// seek, exit and in the background). Pass the saved position to resume, 0 to start over.
/// Episodes get Up Next: the next episode of the show plays after a
/// countdown, resuming where it was left.
///
/// Subtitles (PLAY-007): the sidecar files the library knows for the file
/// are passed to the player (network ones through the stream proxy), and
/// the subtitle track and delay are remembered per show.
///
/// Tracks and sound (PLAY-004): the player picks the audio and subtitle
/// tracks by the active profile's policy (Settings → Playback → Languages
/// and sound) with the title's original language from the library; the
/// audio track and delay are remembered per show with the subtitles, and
/// the profile's sound processing applies (quick toggles in the OSD audio
/// panel change it). A movie of
/// several parts gets the subtitles of each part joined into tracks on the
/// common timeline (LIB-021).
///
/// Seek previews (PLAY-009): the player shows them while scrubbing; they
/// come from the library (sidecar, cache, or generated in the background).
///
/// Skip intro and credits (PLAY-011): the segments the library knows are
/// passed to the player, which offers a button or skips by itself as set
/// in Settings → Playback; playing an episode queues its season for the
/// background analysis.
///
/// Jellyfin (NET-014): the server says how an item of a Jellyfin source
/// plays here; DirectPlay is the item's own stream through the proxy,
/// DirectStream and Transcode open the server's HLS URL. Progress saves
/// are also the server's playback reports, and closing the player stops
/// the playback there.
///
/// Plex (NET-013): an item plays directly through the proxy; [transcode]
/// (a long press on Play, [playWithServerTranscode]) opens the server's
/// transcoder instead. Progress saves are Plex's timeline, so Plex Web
/// shows the position under Continue Watching.
///
/// Handoff (SYNC-003): before the player opens, a short pull asks the other
/// devices where the title is; a newer position of another device wins
/// over [startPositionMs] unless [fromStart]. The progress saves are also
/// the heartbeats of the session ([HandoffController.report]).
/// [positionAtMs] is when [startPositionMs] was true, if another device
/// handed it over (UI-082): anything saved later wins.
///
/// Without [askVersion] a movie with several versions plays its default one:
/// another device asked for it (EXT-002). Media3 is not used then: it tells
/// no state, so the remote could neither see nor control it (EXT-005). With
/// [onUnplayable] a file that cannot be played opens no dialog: nobody may be
/// there to close it, and who asked hears it instead.
///
/// [then]: what plays after it (a playlist, UI-083) instead of the next
/// episode of the show.
///
/// [clear] is asked once the title is known to play here, before anything
/// starts (BUG-272): it closes what plays now. False: not wanted any more.
///
/// [opened] (UI-079): the files the user opened together, this item first;
/// they play one after another instead of the next episode.
///
/// [discMenu]: the menu of the disc opens whatever the settings and the saved
/// position say (PLAY-018). [chosen]: what was chosen in that menu.
///
/// Once [wanted] says no (a newer file was opened, or another title was asked
/// for), a player that is not open yet does not open.
Future<void> playVideo(
  BuildContext context,
  LibraryItem original, {
  List<OpenedFile> opened = const [],
  bool Function()? wanted,
  int startPositionMs = 0,
  bool fromStart = false,
  int? positionAtMs,
  ServerTranscode? transcode,
  bool askVersion = true,
  Future<bool> Function()? clear,
  void Function(Unplayable reason)? onUnplayable,
  List<LibraryItem>? then,
  bool discMenu = false,
  DiscMenuChoice? chosen,
}) async {
  // SRV-025: a title only the user's servers have comes into the library
  // first (BUG-415).
  if (isFamilyItem(original)) {
    return playFamilyTitle(
      context,
      original,
      (context, own) => own.kind == ItemKind.show
          ? Future.sync(() => openItem(context, own))
          : playVideo(
              context,
              own,
              wanted: wanted,
              startPositionMs: startPositionMs,
              fromStart: fromStart,
              positionAtMs: positionAtMs,
              transcode: transcode,
              askVersion: askVersion,
              clear: clear,
              onUnplayable: onUnplayable,
              then: then,
            ),
    );
  }
  // UI-076: the same film pressed again while it is being opened is one
  // press; another film takes its place.
  final opening = VideoOpening.of((
    Services.read(context),
    original.id,
    startPositionMs,
    fromStart,
    positionAtMs,
    transcode,
    then,
    // Opened from outside again (UI-079): a new list, so not the same press.
    opened,
    discMenu,
  ), wanted: wanted);
  if (opening == null) return;
  // MUS-003: music is global state; a video pauses it and offers it back.
  final services = Services.read(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l = context.l10n;
  // A film before this one may still be offering it: from here on this one
  // does, whatever becomes of it.
  _resumeOffer?.withdraw();
  // One that plays now goes on when this title cannot play (BUG-272), and
  // answers for the music until it is closed.
  Object? video;
  // From the menu of a disc: whoever opened the menu answers for it.
  if (chosen == null && (clear == null || !PlayerScreen.anyOpen.value)) {
    video = claimPausedMusic();
  }
  try {
    await _playVideo(
      context,
      original,
      opening,
      opened: opened,
      startPositionMs: startPositionMs,
      fromStart: fromStart,
      positionAtMs: positionAtMs,
      transcode: transcode,
      askVersion: askVersion,
      clear: clear == null
          ? null
          : () {
              video ??= claimPausedMusic();
              return clear();
            },
      onUnplayable: onUnplayable,
      then: then,
      discMenu: discMenu,
      chosen: chosen,
    );
  } finally {
    opening.end();
    // After the film, and when it was dropped or failed on the way (UI-076).
    if (video case final video? when !opening.gaveWay) {
      offerMusicResume(services, messenger, l, video: video);
    }
  }
}

Future<void> _playVideo(
  BuildContext context,
  LibraryItem original,
  VideoOpening opening, {
  required List<OpenedFile> opened,
  required int startPositionMs,
  required bool fromStart,
  required int? positionAtMs,
  required ServerTranscode? transcode,
  required bool askVersion,
  required Future<bool> Function()? clear,
  required void Function(Unplayable reason)? onUnplayable,
  required List<LibraryItem>? then,
  required bool discMenu,
  required DiscMenuChoice? chosen,
}) async {
  // UI-076: pressed on the first screen: the server's reports, the place on
  // another device and the downloaded copy are there a moment later.
  if (Services.read(context) case final s when !s.joined) {
    opening.waiting(context);
    await s.waitJoined();
    opening.ready();
    if (!context.mounted || !opening.wanted) return;
    // App Lock closed the app meanwhile (BUG-267).
    if (s.profileControl.locked) return;
  }
  // LIB-010: a movie with several versions asks which one to play.
  final item = askVersion ? await chooseVersion(context, original) : original;
  if (item == null || !context.mounted || !opening.wanted) return;
  // LIB-020: a disc image and the like say why instead of opening the player.
  if (item.unplayable case final reason?) {
    if (onUnplayable == null) return showUnplayable(context, reason);
    onUnplayable(reason);
    return;
  }
  final services = Services.read(context);
  // SRV-029: away from home, and no way to the own server: said here, not
  // by a player that waits for nothing. Another device that asked hears it
  // from the player as before.
  if (onUnplayable == null) {
    // A downloaded copy needs no server.
    final copy = services.offline?.stateOf(item.id)?.state;
    final server = copy == OfflineState.done
        ? null
        : ownServerOf(services, item);
    if (server != null &&
        !await reachOwnServer(
          context,
          server,
          busy: () => opening.waiting(context),
          answered: opening.ready,
        )) {
      return;
    }
    if (server != null) opening.ready();
    if (!context.mounted || !opening.wanted) return;
    // UI-085: another server or a disk that is off: said at once, and it is
    // asked again in case it has just been turned on.
    if (server == null && services.outOfReach.contains(item.id)) {
      for (final id in services.outOfReach.down) {
        services.availability.retry('source:$id'); // l10n-ignore
      }
      ScaffoldMessenger.maybeOf(context)
        ?..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            // With a button it would stay, right or not, until pressed.
            persist: false,
            content: Text(
              outOfReachText(services, context.l10n, item.filePath),
            ),
            action: switch (refusedSourceOf(services, item.filePath)) {
              final t? => SnackBarAction(
                label: availabilityFixLabel(context.l10n, availabilityFix(t)),
                onPressed: () => runAvailabilityFix(context, t),
              ),
              null => null,
            },
          ),
        );
      return;
    }
  }
  // PLAY-017: a Blu-ray or DVD plays its main title; a protected one says
  // so instead.
  final disc = chosen?.disc ?? await discOf(services.library, item);
  if (!context.mounted || !opening.wanted) return;
  if (disc?.protection != null) {
    const reason = Unplayable.protectedDisc;
    if (onUnplayable == null) return showUnplayable(context, reason);
    onUnplayable(reason);
    return;
  }
  if (clear != null && !await clear()) return;
  if (!context.mounted || !opening.wanted) return;
  final l = context.l10n;
  pauseMusicForVideo(services.music);
  final handoff = services.handoff;
  final start = await handoff.startPosition(
    item,
    startPositionMs,
    fromStart: fromStart,
    requestedAtMs: positionAtMs,
  );
  if (!context.mounted || !opening.wanted) return;
  // PLAY-018: the menu of a Blu-ray opens in place of its film; what is
  // chosen there comes back here. Not when another device asked: nobody may
  // be there to choose.
  final hasMenu = (disc?.menu ?? false) && services.library is LibraryDiscMenu;
  if (hasMenu &&
      chosen == null &&
      transcode == null &&
      onUnplayable == null &&
      opened.length <= 1 &&
      (discMenu || (services.discMenus.value && start == 0))) {
    return playDiscMenu(context, item, disc!, opening: opening, then: then);
  }
  int? backToMenuAtMs;
  var request = await _request(
    services,
    l,
    item,
    start,
    transcode: transcode,
    disc: disc,
    chosen: chosen,
  );
  if (opened.isNotEmpty) {
    request = request.withOpenedSubtitles(opened.first.subtitles);
  }
  if (!context.mounted || !opening.wanted) return;
  // UI-014: track panels across the top with tabs for the remote.
  final tv = FormFactorScope.of(context) == FormFactor.tv;
  // DSN-073: what a guest watches is told to nobody.
  final guest = services.watchesAsGuest;
  final reporter = JellyfinReporter(guest ? null : services.jellyfin);
  // SYNC-011: start/pause/stop of what plays reach Trakt.
  final trakt = TraktScrobbler(guest ? null : services.trakt);
  // PLAY-012: the OSD's cast button reads the engine's position.
  final engineRef = _EngineRef()
    ..item = item
    ..journal = guest ? null : services.forYou.recorder();
  // PLAY-AND-003: Media3 (beta) plays the file natively; the standard
  // player opens when it cannot. PLAY-AND-007: what Auto gives the libmpv
  // fallback (AVI, WMV…) goes there without starting Media3.
  if ((askVersion || (chosen?.plain ?? false)) &&
      androidPlayerChoiceAvailable &&
      services.androidPlayer.value == AndroidPlayer.media3 &&
      media3Plays(request.uri) &&
      media3PlaysDisc(disc) &&
      await media3Chosen(services.library, item, request.uri) &&
      context.mounted) {
    engineRef.player = guest
        ? Object()
        : handoff.begin(item.id, start, durationMs: item.durationMs ?? 0);
    final saver = _saver(services, item, reporter, engineRef, trakt);
    opening.end();
    // It answers once, at its end.
    engineRef.journal?.begin(item.id, start);
    final last = await playInMedia3(
      request,
      // Not to be found again after a restart.
      itemId: guest ? '' : item.id,
      display: services.displayMatch.value,
      audioOutput: services.audioOutputMode.value,
    );
    if (last != null) {
      saver(last.positionMs, last.durationMs);
      handoff.end(player: engineRef.player);
      reporter.close();
      trakt.close();
      unawaited(engineRef.journal?.close());
      return;
    }
    if (!context.mounted || !opening.wanted) return;
  }
  // PLAY-AND-005: the TV follows the video's frame rate while it plays.
  // PLAY-DSK-008: on Windows the monitor does, while the film fills it.
  final display = DisplayMatcher.forDevice(
    tv: services.displayMatch.value,
    onTv: tv,
    window: services.monitorFrameRate.value,
  );
  // PLAY-AND-004: Dolby and DTS untouched to a receiver that takes them
  // (read before the player opens, so the first audio starts right).
  final passthrough = AudioPassthrough(mode: services.audioOutputMode.value);
  await passthrough.prepare();
  final loadNext = opened.length > 1
      ? _openedLoader(
          services,
          l,
          opened.sublist(1),
          reporter,
          engineRef,
          trakt,
        )
      : await _nextLoader(
          services,
          l,
          item,
          reporter,
          playing: engineRef,
          trakt: trakt,
          then: then,
        );
  if (!context.mounted || !opening.wanted) return;
  engineRef.player = guest
      ? Object()
      : handoff.begin(item.id, start, durationMs: item.durationMs ?? 0);
  opening.end();
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => HandoffScope(
        controller: handoff,
        player: engineRef.player,
        child: PlayerScreen(
          loudness: Services.read(context).loudness,
          captionsAfterSkip: Services.read(context)
              .tvMode
              .captionsAfterSkip
              .value,
          filmHaptics: true,
          gamepad: gamepadDrives,
          gamepadOkRight: Services.read(context).tvMode.padOkRight.value,
          request: request,
          engineFactory: engineRef.wrap(
            display.wrap(
              passthrough.wrap(
                guest
                    ? services.filmEngineFactory ?? MediaKitEngine.create
                    : handoff.engineFactory(services.filmEngineFactory),
              ),
            ),
          ),
          onProgress: _saver(services, item, reporter, engineRef, trakt),
          // PLAY-012: «На телевизор» from the player continues there.
          // Not in a queue with files the library does not know (UI-079).
          osdActions: (tv && !hasMenu) || opened.any((f) => f.item == null)
              ? null
              : (context) => [
                  // PLAY-018: not once the next film of a queue plays.
                  if (hasMenu && engineRef.item.id == item.id)
                    DiscMenuButton(
                      onPressed: () {
                        backToMenuAtMs = engineRef
                            .engine
                            ?.state
                            .value
                            .position
                            .inMilliseconds;
                        Navigator.of(context).pop();
                      },
                    ),
                  if (!tv)
                    CastButton(
                      onPick: (device, anchor) => castFromPlayer(
                        context,
                        engineRef.item,
                        device,
                        anchor: anchor,
                        engine: engineRef.engine,
                      ),
                    ),
                ],
          loadNext: loadNext,
          // QA-015: off only stops the countdown; «Далее» stays.
          continuousPlayback: services.continuousPlayback.value,
          subtitleSettings: services.subtitleSettings,
          onSubtitleSettings: services.setSubtitleSettings,
          subtitleLanguages: services.subtitleLanguages,
          onSubtitleMemory: services.saveSubtitleMemory,
          trackPolicy: services.trackPolicy.value,
          audioProcessing: services.audioProcessing,
          onAudioProcessing: services.setAudioProcessing,
          seekStep: Duration(seconds: services.skipSeconds.value),
          skipMode: services.skipMode.value,
          sleepTimer: services.sleepTimer,
          tvLayout: tv,
          onQuickMenu: quickMenuOverFilm(context),
        ),
      ),
    ),
  );
  reporter.close();
  trakt.close();
  unawaited(engineRef.journal?.close());
  await display.restore();
  if (backToMenuAtMs case final at?) {
    if (chosen != null) {
      chosen.backToMenuAtMs = at;
    } else if (context.mounted) {
      await playDiscMenu(context, item, disc!, fromFilmAtMs: at, then: then);
    }
  }
}

/// The video that answers for the paused music: the last one that started.
/// The film it was opened over (from the Finder, UI-079) closes meanwhile and
/// must not offer the music over it.
Object? _musicVideo;

/// A video starts; it gives the answer to [offerMusicResume] when it ends.
Object claimPausedMusic() => _musicVideo = Object();

/// Whether no other video started after the one with this [claim].
bool isLastVideo(Object claim) => identical(claim, _musicVideo);

/// A video starts: true when it paused the music, or takes the place of a
/// film that did (UI-076).
bool pauseMusicForVideo(MusicPlayerController music) {
  _resumeOffer?.withdraw();
  return (music.interruptedByVideo && !music.playing) || music.pauseForVideo();
}

/// The last "Music paused · Resume". Only it may say that the music is not
/// wanted any more: an older one goes away because of another video, and
/// that one offers the music again (UI-076).
_ResumeOffer? _resumeOffer;

class _ResumeOffer {
  _ResumeOffer(this._music, this._messenger);

  final MusicPlayerController _music;
  final ScaffoldMessengerState _messenger;
  late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> bar;

  /// On the screen, not behind another message: only then it can be closed.
  bool _shown = false;

  bool get _current => identical(_resumeOffer, this);

  void shown() {
    // Told once for each scaffold.
    if (_shown) return;
    _shown = true;
    if (!_current) _close();
  }

  void resume() {
    if (_current) _music.resumeAfterVideo();
  }

  /// Another video starts: the offer goes, the music still waits.
  void withdraw() {
    if (!_current) return;
    _resumeOffer = null;
    if (_shown) _close();
  }

  void _close() {
    if (_messenger.mounted) bar.close();
  }

  void closed(SnackBarClosedReason reason) {
    if (!_current) return;
    _resumeOffer = null;
    if (reason != SnackBarClosedReason.action) _music.dismissInterruption();
  }
}

/// After a video that paused the music: "Music paused · Resume". [queued]:
/// after the message on the screen (why the video did not play), not in its
/// place. [video]: see [claimPausedMusic].
void offerMusicResume(
  AppServices services,
  ScaffoldMessengerState? messenger,
  AppLocalizations l, {
  required Object video,
  bool queued = false,
}) {
  if (!identical(video, _musicVideo)) return;
  final music = services.music;
  if (!music.interruptedByVideo) return;
  if (messenger == null || !messenger.mounted) {
    music.dismissInterruption();
    return;
  }
  _resumeOffer?.withdraw();
  if (!queued) messenger.removeCurrentSnackBar();
  final offer = _ResumeOffer(music, messenger);
  offer.bar = messenger.showSnackBar(
    SnackBar(
      key: const ValueKey('music-resume-offer'),
      content: Text(l.musicPausedByVideo),
      duration: const Duration(seconds: 8),
      // BUG-178: with an action Flutter keeps it until it is pressed.
      persist: false,
      onVisible: offer.shown,
      action: SnackBarAction(
        key: const ValueKey('music-resume'),
        label: l.musicResume,
        onPressed: offer.resume,
      ),
    ),
  );
  _resumeOffer = offer;
  unawaited(offer.bar.closed.then(offer.closed));
}

/// The title of the series [id]: the second line of the system's player
/// widget under an episode (BUG-281).
Future<String?> _titleOf(Library library, String id) async {
  try {
    return (await library.item(id))?.title;
  } catch (e) {
    debugPrint('Title of $id not read: $e');
    return null;
  }
}

Future<PlayRequest> _request(
  AppServices services,
  AppLocalizations l,
  LibraryItem item,
  int startMs, {
  bool eager = true,
  ServerTranscode? transcode,
  DiscPlayback? disc,
  DiscMenuChoice? chosen,
}) async {
  final series = item.kind == ItemKind.episode ? item.showId : null;
  final picked = chosen?.uri;
  final base = picked ?? await playbackUriOf(services.library, item);
  final server = await _serverStream(services, item, startMs, transcode);
  // SRV-013: through a relay the own server's copy at the relay cap plays.
  final relay = server == null && base == item.playbackUri
      ? await relayCopyOf(services.library, item)
      : null;
  final uri = server ?? relay ?? base;
  // PLAY-017: chapters, angles and stream languages of a disc title.
  final title = server == null ? chosen?.title ?? disc?.main : null;
  final angles = title?.angleUris ?? const <String>[];
  // Segments are times in the item's own file.
  final skips =
      base == item.playbackUri && services.skipMode.value != SkipMode.off;
  return PlayRequest(
    uri: uri,
    title: item.kind == ItemKind.episode
        ? '${episodeCode(l, item)}  ${item.title}'
        : item.title,
    artist: series == null ? null : await _titleOf(services.library, series),
    startPositionMs: startMs,
    artworkUri: item.backdropUrl,
    artworkLater: () => item.posterUrl,
    durationMs: item.durationMs,
    subtitles: await sidecarSubtitles(services.library, item),
    subtitleSearch: subtitleSearchFor(
      services.library,
      services.secureStore,
      item,
    ),
    seriesKey: series,
    subtitleMemory: series == null
        ? null
        : await services.subtitleMemory(series),
    originalLanguage: await originalLanguageOf(services.library, item),
    // A timeline of several parts (LIB-020) has no previews of its own; a
    // server stream has the file's timeline.
    trickplay: base == item.playbackUri
        ? trickplayOf(services.library, item, eager: eager)
        : null,
    skipSegments: skips
        ? await skipSegmentsOf(services.library, item, analyze: eager)
        : const [],
    // BUG-084: the season is analysed while the episode plays; the player
    // picks up the opening and ending as soon as they are stored. An Up
    // Next episode (not eager) queues its season once it really plays.
    refreshSkipSegments: skips && item.kind == ItemKind.episode
        ? skipSegmentsRefresher(services.library, item, analyzeFirst: !eager)
        : null,
    chapters: title == null || title.chaptersMs.length < 2
        ? null
        : discChapters(title),
    angles: angles.length > 1 && angles.contains(uri) ? angles : const [],
    streamLanguages: title == null
        ? const {}
        : {
            for (final s in title.streams)
              if (s.language.isNotEmpty) s.id: s.language,
          },
    audioStream: chosen?.step?.audio,
    subtitleStream: chosen?.step?.subtitle,
    fileFacts: await appleEngineFacts(services, item, uri),
    // SRV-031: away from home the quality follows the connection.
    quality: uri == base && disc == null
        ? await serverQualityOf(services.library, item)
        : null,
  );
}

/// What [item] plays if it is a Blu-ray or DVD (PLAY-017); null for other
/// files or when the library cannot tell.
Future<DiscPlayback?> discOf(Library library, LibraryItem item) async {
  if (library is! LibraryDisc) return null;
  try {
    return await (library as LibraryDisc).discPlayback(item);
  } catch (e) {
    debugPrint('Disc of ${item.id} not read: $e');
    return null;
  }
}

/// The chapters of a disc title for the player's chapter list.
List<PlaybackChapter> discChapters(DiscTitle title) => [
  for (final ms in title.chaptersMs)
    PlaybackChapter(start: Duration(milliseconds: ms)),
];

/// `RELAY_MAX_BITRATE_KBPS` of the core.
const relayCapKbps = 4000;

/// The URI of the own server's copy of [item] at the relay cap when the
/// server is reached through a relay now and the copy is ready (SRV-013);
/// null otherwise (the file plays as is, and the server makes the copy for
/// the next time).
Future<String?> relayCopyOf(Library library, LibraryItem item) async {
  if (library is! LibraryRemoteAccess) return null;
  final remote = library as LibraryRemoteAccess;
  try {
    // BUG-722: a file below the cap gains nothing from a copy at the cap,
    // and making one keeps the home server busy while the film plays.
    final file = (await remote.liveQuality(item))?.fileKbps;
    if (file != null && file <= relayCapKbps) return null;
    final play = await remote.relayPlay(item);
    if (play == null) return null;
    debugPrint(
      'Via relay (cap ${play.maxBitrateKbps} kbit/s): '
      '${play.uri == null ? 'original, copy being made' : 'copy'}',
    );
    return play.uri;
  } catch (e) {
    debugPrint('Relay copy of ${item.id} not asked: $e');
    return null;
  }
}

/// The HLS URL of [item] when its Jellyfin server streams it for this
/// device (DirectStream or Transcode), or its Plex server transcodes it
/// on request ([transcode], NET-013); null for direct play, items of
/// other sources, or when the server cannot be asked (the file then plays
/// as is).
Future<String?> _serverStream(
  AppServices services,
  LibraryItem item,
  int startMs,
  ServerTranscode? transcode,
) async {
  final link = services.jellyfin;
  if (link == null) return null;
  try {
    return (await link.playback(
      item.id,
      startMs: startMs,
      forceTranscode: transcode != null,
      maxBitrate: transcode?.maxBitrate,
    ))?.url;
  } catch (e) {
    debugPrint('Server playback of ${item.id} not planned: $e');
    return null;
  }
}

/// The HLS URL of [item] from its media server, transcoded from [startMs]
/// for a cast receiver (PLAY-012); null when the item is not on one or the
/// server cannot.
Future<String?> serverStreamUrl(
  AppServices services,
  LibraryItem item,
  int startMs,
) => _serverStream(services, item, startMs, const ServerTranscode());

/// The progress path of the player (library, handoff, media server) for a
/// cast session of [item] (PLAY-012). The handoff session is taken over
/// when the player that started it has closed.
void Function(int, int) castProgressSaver(
  AppServices services,
  LibraryItem item,
  JellyfinReporter reporter, {
  WatchRecorder? journal,
}) {
  final save = _saver(services, item, reporter);
  final handoff = services.handoff;
  final guest = services.watchesAsGuest;
  return (pos, dur) {
    if (guest) return;
    if (handoff.playingItemId != item.id) {
      handoff.begin(item.id, pos, durationMs: dur);
    }
    save(pos, dur);
    journal?.report(item.id, pos, dur);
  };
}

/// Keeps the engine the player made (PLAY-012: the cast button pauses it
/// and casts from its position).
class _EngineRef {
  PlayerEngine? engine;

  /// The item playing now (Up Next moves it on).
  late LibraryItem item;

  /// Its handoff session ([HandoffController.begin]).
  Object? player;

  /// DSN-018: what is watched here, for «Для вас сейчас».
  WatchRecorder? journal;

  PlayerEngineFactory wrap(PlayerEngineFactory base) =>
      ({bool video = true}) => engine = base(video: video);
}

/// A transcode on the media server the user asked for (NET-013).
class ServerTranscode {
  const ServerTranscode({this.maxBitrate});

  /// Upper bound of the bit rate, bit/s; null keeps the source quality.
  final int? maxBitrate;
}

/// The quality steps of [playWithServerTranscode]: bit rate (bit/s) or
/// null for the source quality, with the label key.
const serverTranscodeSteps = <int?>[null, 8000000, 4000000, 1500000];

/// Long press on Play (NET-013): for an item of a media server (Plex,
/// Jellyfin, Emby), asks how the server should transcode it — the source
/// quality or a lower one for a slow connection — and plays it so. Does
/// nothing for items of other sources (they always play as they are).
Future<void> playWithServerTranscode(
  BuildContext context,
  LibraryItem item, {
  int startPositionMs = 0,
}) async {
  final services = Services.read(context);
  if (!services.joined) await services.waitJoined();
  final link = services.jellyfin;
  if (link == null) return;
  bool server;
  try {
    server = await link.isServerItem(item.id);
  } catch (e) {
    debugPrint('Server of ${item.id} not known: $e');
    server = false;
  }
  if (!server || !context.mounted) return;
  final l = context.l10n;
  final choice = await showKDialog<ServerTranscode>(
    context: context,
    builder: (context) => KWindow(
      key: const ValueKey('server-transcode-dialog'),
      title: l.detailTranscodeTitle,
      message: l.detailTranscodeHint,
      actions: [
        KButton(label: l.commonCancel, onPressed: () => Navigator.pop(context)),
      ],
      child: Column(
        children: [
          for (final (i, bitrate) in serverTranscodeSteps.indexed)
            KChoiceTile(
              key: ValueKey('server-transcode-$i'),
              plate: true,
              autofocus: i == 0,
              selected: false,
              onTap: () =>
                  Navigator.pop(context, ServerTranscode(maxBitrate: bitrate)),
              title: Text(switch (bitrate) {
                null => l.detailTranscodeOriginal,
                8000000 => l.detailTranscode1080,
                4000000 => l.detailTranscode720,
                _ => l.detailTranscode480,
              }),
            ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  await playVideo(
    context,
    item,
    startPositionMs: startPositionMs,
    transcode: choice,
  );
}

/// Original language of [item]'s title for the "Original" audio and
/// subtitle languages (PLAY-004); null if the library cannot tell.
Future<String?> originalLanguageOf(Library library, LibraryItem item) async {
  if (library is! LibraryOriginalLanguage) return null;
  try {
    return await (library as LibraryOriginalLanguage).originalLanguage(item.id);
  } catch (e) {
    debugPrint('Original language of ${item.id} not read: $e');
    return null;
  }
}

/// What the player opens for [item] (LIB-020): all parts of a split movie
/// or a DVD title set as one mpv EDL timeline, else the item's own URI.
/// Progress stays with the item.
Future<String> playbackUriOf(Library library, LibraryItem item) async {
  if (library is! LibraryParts) return item.playbackUri;
  try {
    final parts = await (library as LibraryParts).playParts(item);
    // A disc image's main title is inside the image (PLAY-017): one file
    // that is not the item's own.
    if (parts.length > 1 ||
        (parts.length == 1 && parts.single != item.playbackUri)) {
      return partsUri(parts);
    }
  } catch (e) {
    debugPrint('Parts of ${item.id} not read: $e');
  }
  return item.playbackUri;
}

/// Tells why [item]'s file cannot be played (LIB-020), in place of the
/// player.
Future<void> showUnplayable(BuildContext context, Unplayable reason) {
  final l = context.l10n;
  return showKDialog<void>(
    context: context,
    builder: (context) => KWindow(
      key: const ValueKey('unplayable-dialog'),
      title: l.libraryUnplayableTitle,
      message: switch (reason) {
        Unplayable.discImage => l.libraryUnplayableDiscImage,
        Unplayable.protectedDisc => l.libraryUnplayableProtectedDisc,
        Unplayable.other => l.libraryUnplayableOther,
      },
      actions: [
        KButton(
          label: l.libraryUnplayableOk,
          onPressed: () => Navigator.pop(context),
        ),
      ],
    ),
  );
}

/// Subtitle files of [item]'s file from the library, for the player; null
/// if the library cannot tell (the player then looks next to local files
/// itself).
Future<List<ExternalSubtitle>?> sidecarSubtitles(
  Library library,
  LibraryItem item,
) async {
  if (library is! LibrarySubtitles) return null;
  final sidecars = library as LibrarySubtitles;
  try {
    final subs = await sidecars.sidecarSubtitles(item);
    return [
      for (final s in subs)
        ExternalSubtitle(
          uri: s.uri,
          title: s.name,
          language: s.language,
          forced: s.forced,
          hearingImpaired: s.hearingImpaired,
          isDefault: s.isDefault,
          parts: s.parts,
        ),
    ];
  } catch (e) {
    debugPrint('Sidecar subtitles of ${item.id} not read: $e');
    return null;
  }
}

/// Saves a progress report of the player (every second, SYNC-014) and
/// sends it as the heartbeat of the handoff session (SYNC-003) and to a
/// Jellyfin server (NET-014) or a Plex server's timeline (NET-013).
void Function(int, int) _saver(
  AppServices services,
  LibraryItem item,
  JellyfinReporter reporter, [
  _EngineRef? playing,
  TraktScrobbler? trakt,
]) {
  final writer = ProgressWriter(services.keepsPlace);
  return (pos, dur) {
    playing?.item = item;
    writer.add(
      Progress(
        itemId: item.id,
        positionMs: pos,
        durationMs: dur,
        updatedAt: DateTime.now(),
      ),
    );
    services.handoff.report(item.id, pos, dur, player: playing?.player);
    reporter.report(item.id, pos);
    trakt?.report(item.id, pos, dur);
    playing?.journal?.report(item.id, pos, dur);
  };
}

/// Writes the progress reports of one player in order, one at a time; a
/// report that comes while a write runs replaces the one waiting, so only
/// the latest position is written next (SYNC-014).
class ProgressWriter {
  ProgressWriter(this._save);

  final Future<void> Function(Progress) _save;
  Progress? _next;
  bool _busy = false;

  void add(Progress p) {
    _next = p;
    if (!_busy) unawaited(_drain());
  }

  Future<void> _drain() async {
    _busy = true;
    for (var p = _next; p != null; p = _next) {
      _next = null;
      try {
        await _save(p);
      } catch (e) {
        debugPrint('Progress of ${p.itemId} not saved: $e');
      }
    }
    _busy = false;
  }
}

/// Up Next: the next episode of the show, from its saved position if it is
/// in progress; after the last one, and after a movie, the next title of the
/// franchise (META-044). With continuous playback off (Settings →
/// Playback, UI-016) the card still comes, without the countdown (QA-015).
/// With [then] it is the first of those instead.
Future<Future<UpNextItem?> Function()?> _nextLoader(
  AppServices services,
  AppLocalizations l,
  LibraryItem item,
  JellyfinReporter reporter, {
  _EngineRef? playing,
  TraktScrobbler? trakt,
  List<LibraryItem>? then,
}) async {
  final library = services.library;
  final franchises = library is LibraryFranchises
      ? library as LibraryFranchises
      : null;
  // Not known (a title that has just left the library) is not a reason not
  // to play: the player says what is wrong with the file itself.
  Future<FranchiseNext?> franchiseNext() async {
    try {
      return await franchises?.franchiseNext(item.id);
    } catch (e) {
      debugPrint('Next title after ${item.id} not read: $e');
      return null;
    }
  }

  // A playlist goes on in its own order (UI-083), past what cannot play.
  final rest = then?.skipWhile((i) => i.unplayable != null).toList();
  final episode = item.kind == ItemKind.episode;
  if (rest != null) {
    if (rest.isEmpty) return null;
  } else if (!episode &&
      // Only a movie something follows gets a loader: after any other one the
      // player plays it again.
      (item.kind != ItemKind.movie || await franchiseNext() == null)) {
    return null;
  }
  return () async {
    final own =
        rest?.first ?? (episode ? await library.nextEpisode(item.id) : null);
    final other = own == null ? await franchiseNext() : null;
    final next = own ?? other?.play;
    if (next == null) return null;
    final start = resumePositionMs(await library.progress(next.id));
    return UpNextItem(
      request: await _request(services, l, next, start, eager: false),
      onProgress: _saver(services, next, reporter, playing, trakt),
      loadNext: await _nextLoader(
        services,
        l,
        next,
        reporter,
        playing: playing,
        trakt: trakt,
        then: rest?.sublist(1),
      ),
      franchiseTitle: other?.title.title,
      episode: next.kind == ItemKind.episode,
      picture: _nextPicture(services, next),
    );
  };
}

/// The frame of the «Next» card (DSN-054): the title is seen, not only
/// named; hidden while spoilers are.
WidgetBuilder _nextPicture(AppServices services, LibraryItem next) =>
    (context) => WatchedStill(
      url: next.backdropUrl ?? posterOf(context, next),
      seed: next.title,
      dot: false,
      hiddenLabel: next.kind == ItemKind.episode && services.hideSpoilers.value
          ? '${next.episode ?? ''}'
          : null,
    );

/// A video the user opened from outside the app (UI-079).
class OpenedFile {
  const OpenedFile(this.path, {this.item, this.subtitles = const []});

  final String path;

  /// The title of the library the file belongs to, playing this very file.
  final LibraryItem? item;

  /// Subtitle files opened together with it.
  final List<ExternalSubtitle> subtitles;

  /// The file as it is, outside the library.
  PlayRequest get request => PlayRequest(
    uri: path,
    title: path.split(RegExp(r'[\\/]')).last,
  ).withOpenedSubtitles(subtitles);
}

/// Plays [files] one after another (UI-079): a file of the library as its
/// title, from the saved position; any other one without progress.
Future<void> playOpenedFiles(
  BuildContext context,
  List<OpenedFile> files, {
  bool Function()? wanted,
}) async {
  final first = files.first;
  final item = first.item;
  if (item == null) {
    return playLooseFile(
      context,
      first.request,
      audio: false,
      after: files.sublist(1),
    );
  }
  final library = Services.read(context).library;
  final start = resumePositionMs(await library.progress(item.id));
  if (!context.mounted) return;
  await playVideo(
    context,
    item,
    opened: files,
    wanted: wanted,
    startPositionMs: start,
  );
}

/// Up Next of files opened together (UI-079): [files] in their order. One
/// that cannot be played is left out.
Future<UpNextItem?> Function()? _openedLoader(
  AppServices services,
  AppLocalizations l,
  List<OpenedFile> files,
  JellyfinReporter reporter,
  _EngineRef playing,
  TraktScrobbler? trakt,
) {
  final at = files.indexWhere((f) => f.item?.unplayable == null);
  if (at < 0) return null;
  final next = files[at];
  final item = next.item;
  final handoff = services.handoff;
  return () async {
    final loadNext = _openedLoader(
      services,
      l,
      files.sublist(at + 1),
      reporter,
      playing,
      trakt,
    );
    if (item == null) {
      return UpNextItem(
        request: next.request,
        onProgress: (_, _) {},
        // The other devices do not hear about this file.
        onStart: () {
          reporter.leave();
          unawaited(playing.journal?.leave());
          handoff.leave(player: playing.player);
        },
        loadNext: loadNext,
      );
    }
    final start = resumePositionMs(await services.library.progress(item.id));
    final request = await _request(services, l, item, start, eager: false);
    return UpNextItem(
      request: request.withOpenedSubtitles(next.subtitles),
      onProgress: _saver(services, item, reporter, playing, trakt),
      // After a file outside the library there is no session to go on with.
      onStart: () {
        if (handoff.playingItemId != null) return;
        playing.player = handoff.begin(
          item.id,
          start,
          durationMs: item.durationMs ?? 0,
          player: playing.player,
        );
      },
      loadNext: loadNext,
      picture: _nextPicture(services, item),
    );
  };
}

/// Starts [tracks] from [index] in the music player.
void playTracks(BuildContext context, List<LibraryItem> tracks, int index) {
  Services.read(context).music
      .play([for (final t in tracks) trackRequest(t)], index: index);
}

/// [t] for the music player.
PlayRequest trackRequest(LibraryItem t) => PlayRequest(
  uri: t.playbackUri,
  itemId: t.id,
  title: t.title,
  artist: t.artist,
  album: t.album,
  artworkLater: () => t.posterUrl,
  durationMs: t.durationMs,
);

/// Plays a file outside the library (the file browser, "Open with
/// Kinolune", UI-022): audio in the music player, video in the fullscreen
/// player without progress ([playOutsideLibrary]). [after]: what plays next
/// (UI-079).
Future<void> playLooseFile(
  BuildContext context,
  PlayRequest request, {
  required bool audio,
  List<OpenedFile> after = const [],
}) async {
  final services = Services.read(context);
  final l = context.l10n;
  if (audio) {
    services.music.play([request]);
    return;
  }
  // A title of the library may be among what plays next.
  final known = after.any((f) => f.item != null) && !services.watchesAsGuest;
  final reporter = JellyfinReporter(
    services.watchesAsGuest ? null : services.jellyfin,
  );
  final trakt = known ? TraktScrobbler(services.trakt) : null;
  final handoff = services.handoff;
  final player = Object();
  final playing = _EngineRef()
    ..player = player
    ..journal = known ? services.forYou.recorder() : null;
  await playOutsideLibrary(
    context,
    request,
    // BUG-272: its session needs the engine, as in [playVideo].
    engineFactory: known
        ? handoff.engineFactory(services.filmEngineFactory, player: player)
        : services.filmEngineFactory,
    loadNext: _openedLoader(services, l, after, reporter, playing, trakt),
  );
  if (known) {
    reporter.close();
    trakt?.close();
    unawaited(playing.journal?.close());
    handoff.end(player: player);
  }
}

/// Marks of the pages that grow out of the mini player.
const _nowPlayingOrigin = 'now-playing';

/// «Now Playing» is open: the idle screen of a TV stands over it, with the
/// cover (DSN-074).
bool get nowPlayingOpen => _nowPlayingOpen > 0;
int _nowPlayingOpen = 0;

/// Opens «Now Playing». From the mini player ([cover] and [body] of it) the
/// page grows out of the capsule and the cover flies to its place; pulled
/// down it goes back (DSN-054).
void openNowPlaying(
  BuildContext context, {
  BuildContext? cover,
  BuildContext? body,
}) {
  final services = Services.read(context);
  final d = KDensity.of(context);
  FilmOrigin.mark(
    cover,
    _nowPlayingOrigin,
    radius: 26,
    within: body,
    withinRadius: 36,
    // The track may change while the page is open.
    art: (_) => ListenableBuilder(
      listenable: services.music,
      builder: (context, _) =>
          player.Artwork(request: services.music.current, radius: 0),
    ),
  );
  _nowPlayingOpen++;
  Navigator.of(context, rootNavigator: true)
      .push(
        filmRoute(
          context,
          _nowPlayingOrigin,
          (context) => NowPlayingScreen(
            controller: services.music,
            tv: d.isTv,
            activity: TvInputSignal.instance,
            onSaveQueue: saveQueueAsPlaylist,
            // MUS-006: tags, .lrc next to the track, then LRCLIB.
            lyrics: services.lyrics.load,
            lamp: (track, child) => PlayingRoom(
              url: track.artworkUri,
              seed: coverSeedOf(track),
              child: child,
            ),
            route: (page) => MaterialPageRoute<void>(builder: page),
            landing: (cover, radius) =>
                FilmLanding(radius: radius, child: cover),
            // MUS-015: «Продолжить на…» / «Забрать сюда» (hidden while no other
            // device is paired).
            tools: (layout) => [
              if (MusicHandoffButton.shownIn(context))
                MusicHandoffButton(layout: layout),
            ],
          ),
          pull: true,
        ),
      )
      .whenComplete(() => _nowPlayingOpen--)
      .ignore();
}
