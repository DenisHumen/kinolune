// SPDX-License-Identifier: MPL-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Small non-secret UI preferences (interface language…). Secrets go to
/// [SecureStore](secure_store.dart), library data to pa_library.
abstract class Preferences {
  Future<String?> read(String key);
  Future<void> write(String key, String? value);

  /// BCP 47 tag of the chosen UI language; absent = follow the system.
  static const locale = 'ui_locale';

  /// 'false' keeps playing here when another device takes the title over
  /// (SYNC-003); absent = pause.
  static const takeoverPause = 'sync_takeover_pause';
  static const remoteAllowed = 'remote_allowed';
  static const remotePanel = 'remote_panel';

  /// DSN-078: 'false' keeps unfinished films off the panel of Kinolune OS
  /// Desktop; absent = shown.
  static const desktopPanel = 'desktop_panel';

  /// EXT-005: id of the device the watch started a title on last.
  static const watchLastDevice = 'watch_last_device';

  /// BUG-072: milliseconds since the epoch until which the Home banner
  /// «Присоединиться к вашим устройствам?» stays hidden («Не сейчас»).
  static const familyOfferSnoozedUntil = 'family_offer_snoozed_until';

  /// SUB-014: 'true' — metadata and subtitles through Kinolune+; absent =
  /// off.
  static const providerProxy = 'provider_proxy';

  /// SUB-030: 'false' turns the anonymous count of installs off; absent =
  /// on.
  static const installCount = 'install_count';

  /// SUB-030: 'shown' once the Home card about the count was on the screen,
  /// 'answered' after «Понятно», «Выключить» or the switch.
  static const installCountNotice = 'install_count_notice';

  /// SUB-028: the last answer to the card about the end of free Kinolune+,
  /// `<end, Unix ms> <PlusFreeEndStage>`.
  static const plusFreeEndAnswer = 'plus_free_end_answer';

  /// SUB-030: the UTC day counted last; with the day's random id after a
  /// space while the backend did not answer.
  static const installCountDay = 'install_count_day';

  /// SUB-030: 'true' after the first count of this install.
  static const installCountKnown = 'install_count_known';

  /// BUG-072: JSON list of the nearby devices already notified about
  /// («Найдено ваше устройство»), `<family>/<name>` (`…/src` once for the
  /// same source), the newest last.
  static const familyNoticeSeen = 'family_notice_seen';

  /// SUB-043: 'true' while the person has not read that cloud sync went on
  /// by itself.
  static const cloudNewsUnread = 'cloud_news_unread';

  /// SUB-051: 'true' after «Не сейчас» to the key at our backend.
  static const accountKeysLater = 'account_keys_later';

  /// 'true' shows the Twitch section in the navigation (UI-002).
  static const showTwitch = 'nav_show_twitch';

  /// 'true' stops animated emotes in the Twitch chat (TWI-012).
  static const twitchChatPauseAnimations = 'twitch_chat_pause_animations';

  /// 'true' once the chat offered an account signed in without the chat
  /// permission to allow it (BUG-108): the offer comes once per device,
  /// whatever the answer.
  static const twitchChatUpgradeOffered = 'twitch_chat_upgrade_offered';

  /// 'true' once [profile] was told that its conversations in the Twitch
  /// chat are kept (TWI-053).
  static String twitchHistoryNote(String profile) =>
      'twitch_history_note_$profile';

  /// Deletions from the chat history that waited for «Undo» when the app
  /// was closed (TWI-053), JSON; carried out by the next start.
  static const twitchHistoryPending = 'twitch_history_pending';

  /// Chat filters and highlights of a profile (TWI-024), JSON of
  /// `ChatSettings`; [profile] is the profile's `syncId` (`default` for the first one).
  static String twitchChatSettings(String profile) =>
      'twitch_chat_settings_$profile';

  /// The music queue of a profile (MUS-003): JSON of
  /// `MusicPlayerController.snapshot`; [profile] is the profile's `syncId`
  /// (`default` without profiles).
  static String musicQueue(String profile) => 'music_queue_$profile';

  /// Smart playlists of a profile (MUS-003): JSON list of
  /// `SmartPlaylist` rules.
  static String musicSmartPlaylists(String profile) =>
      'music_smart_playlists_$profile';

  /// 'true' blurs overviews and stills of unseen episodes (UI-010, Hide
  /// Spoilers); absent = off.
  static const hideSpoilers = 'library_hide_spoilers';

  /// 'false' stops muting the cards of watched movies, shows and episodes
  /// (UI-068, «Приглушать просмотренное»); absent = on.
  static const dimWatched = 'library_dim_watched';

  /// 'true' lists fully watched movies and shows after the others in the
  /// sections and smart shelves (UI-069, «Просмотренное в конце списка»);
  /// absent = off.
  static const watchedLast = 'library_watched_last';

  /// Items hidden from «Продолжить просмотр» (UI-063): JSON map of
  /// `<profile>/<item or show id>` → the progress time (ms) they were
  /// hidden at; absent = none. Kept on this device, not synced.
  static const continueHidden = 'home_continue_hidden';

  /// Legacy (UI-041 … DSN-029 first cut): 'true' showed the advanced
  /// sections of every Settings group. Read once and moved to
  /// [settingsAdvancedGroups] (ADR-0232): 'true' opens every group.
  static const settingsAdvanced = 'settings_advanced';

  /// 'true' shrinks the desktop and tablet sidebar to icons (DSN-035);
  /// absent = the full sidebar. Kept per device, not synced.
  static const sidebarCollapsed = 'sidebar_collapsed';

  /// 'true' puts the sections of a wide window into a sidebar instead of the
  /// bar at the top (DSN-053). Kept per device, not synced.
  static const navSidebar = 'nav_sidebar';

  /// Settings groups whose «Дополнительно» is open (ADR-0232): their
  /// `SettingsGroup` names, comma-separated; absent = none.
  static const settingsAdvancedGroups = 'settings_advanced_groups';

  /// Recent search queries (UI-011), a JSON list, newest first.
  static const searchHistory = 'search_history';

  /// 'list' shows a library view (`movies`, `shows`) as a list (UI-008).
  static String libraryLayout(String view) => 'library_layout_$view';

  /// 'true' makes the file browser (UI-006) show file names instead of
  /// recognized titles; absent = titles.
  static const browserShowFileNames = 'browser_show_file_names';

  /// 'false' makes SFTP sources refuse RSA host and user keys (NET-006,
  /// RUSTSEC-2023-0071); absent = accepted.
  static const sshRsaKeys = 'sources_ssh_rsa_keys';

  /// 'false' keeps lyrics lookups on the device: no LRCLIB (MUS-006);
  /// absent = LRCLIB is asked for lyrics the files do not have.
  static const lyricsOnline = 'music_lyrics_online';

  /// 'false' turns off continuous playback: no Up Next after an episode
  /// (UI-016); absent = on.
  static const continuousPlayback = 'playback_continuous';

  /// 'true': «Уменьшить прозрачность» (DSN-030) — liquid glass becomes
  /// opaque panels without blur and the drifting light under pages goes
  /// out; absent = off (the system high-contrast flag still applies).
  static const reduceTransparency = 'reduce_transparency';

  /// Name of the colour palette (`design/tokens/palettes/<name>`) picked
  /// in the hidden comparison row of «Оформление» (DSN-036); absent = the
  /// app's default palette (`KColors.defaultPalette`).
  static const designPalette = 'design_palette';

  /// 'false' turned off «Персональные подборки» (LIB-032) for everybody;
  /// what a profile starts from ([profileRecommendations]).
  static const recommendationsEnabled = 'recommendations_enabled';

  /// 'false' turns off haptic feedback on phones (UI-062); absent = on.
  static const hapticsEnabled = 'haptics_enabled';

  /// Strength of the haptic feedback (UI-062), a `HapticIntensity` name;
  /// absent = medium.
  static const hapticsIntensity = 'haptics_intensity';

  /// 'true' / 'false': «Вибрация в такт звуку» (PLAY-023); absent = on for
  /// the iPhone, off elsewhere (`FilmHaptics.onByDefault`).
  static const filmHaptics = 'haptics_film';

  /// Its strength in percent; absent = `FilmHaptics.defaultStrength`.
  static const filmHapticsStrength = 'haptics_film_strength';

  /// 'true': «Только громкие сцены»; absent = off.
  static const filmHapticsLoudOnly = 'haptics_film_loud_only';

  /// DSN-064: how loud the app plays, whole per cent; absent = 100. Only a
  /// computer changes it, elsewhere the system does.
  static const loudness = 'loudness';

  /// When «Удерживайте ОК» was shown last on this TV (DSN-073).
  static const tvHoldHintAt = 'tv_hold_hint_at';

  /// 'true' / 'false': «Звуки интерфейса» (UI-065); absent = on for TV,
  /// off elsewhere (`UiSounds.onByDefault`).
  static const uiSounds = 'ui_sounds';

  /// TV-005: 'true' — this computer starts in the TV mode.
  static const tvModeOnStart = 'tv_mode_on_start';

  /// BUG-257: «Размер интерфейса» of the TV mode, '115' or '130' per cent;
  /// absent = 100.
  static const tvModeSize = 'tv_mode_size';

  /// DSN-074: the idle screen of the TV mode comes after so many minutes,
  /// '0' never; absent = 5.
  static const tvAmbientAfter = 'tv_ambient_after';

  /// DSN-073: 'true': Home of a TV has more shelves and no large picture
  /// («Больше полок»); absent = the large picture.
  static const tvHomeDense = 'tv_home_dense';

  /// DSN-073: 'false': the large picture of a TV's Home stays a picture
  /// («Оживающие кадры»); absent = it comes alive.
  static const tvLivingStills = 'tv_living_stills';

  /// DSN-063: the monitor of the TV mode, by its own id; absent = never asked.
  static const tvDisplay = 'tv_display';

  /// DSN-073: 'true': «Personal» is a tab of the top bar of a TV; absent = it
  /// opens from the screen of the profiles.
  static const tvPersonalTab = 'tv_personal_tab';

  /// DSN-073: 'true': a gamepad or a television that was just connected opens
  /// the TV mode of a computer; absent = nothing happens.
  static const tvOpenOnDevice = 'tv_open_on_device';

  /// DSN-073: 'true': «OK» is the right button of a gamepad and Back the
  /// lower one; absent = the other way round.
  static const tvPadOkRight = 'tv_pad_ok_right';

  /// DSN-073: 'false': no hints of what the remote can do besides; absent =
  /// one in an evening.
  static const tvHints = 'tv_hints';

  /// DSN-075: 'true': subtitles for the part heard again after a skip back.
  static const tvCaptionsAfterSkip = 'tv_captions_after_skip';

  /// DSN-067: how high the large pictures of titles were raised on a TV,
  /// JSON `{id: step}`; absent = none.
  static const tvRaisedPictures = 'tv_raised_pictures';

  /// DSN-062: the sizes of screens this device is too slow for in the TV mode,
  /// `3840x2160,…`; absent = none.
  static const tvQuietScreens = 'tv_quiet_screens';

  /// DSN-062: the sizes of screens the trial scene was drawn in time on;
  /// absent = it was not tried yet.
  static const tvTriedScreens = 'tv_tried_screens';

  /// SUB-023: 'true' — the experimental achievements are on, on this device.
  static const experimentalAchievements = 'experimental_achievements';

  /// PLAY-APL-014: 'true' — films play on our own Apple engine (Mac, iPhone).
  static const appleEngine = 'experimental_apple_engine';

  /// MUS-011: 'true' — music plays through the own engine, on this device
  /// (iPhone, iPad, Mac).
  static const experimentalOwnAudio = 'experimental_own_audio';

  /// SUB-023: 'false' — no window / no sound of an unlocked achievement.
  static const achievementWindow = 'achievement_window';
  static const achievementSound = 'achievement_sound';

  /// Seconds the player's skip buttons, arrow keys and double tap jump
  /// (UI-013); absent = 10.
  static const skipSeconds = 'playback_skip_seconds';

  /// PLAY-018: 'false' — a Blu-ray plays its film at once, without the menu
  /// of the disc.
  static const discMenus = 'playback_disc_menus';

  /// PLAY-DSK-005: 'true' — the other monitors go dark while a film fills
  /// one of them.
  static const dimOtherDisplays = 'playback_dim_other_displays';

  /// PLAY-DSK-008: 'true' — the monitor takes the video's frame rate while a
  /// film fills it (Windows).
  static const monitorFrameRate = 'playback_monitor_frame_rate';

  /// What the player does in intros and credits (PLAY-011), a `SkipMode`
  /// name; absent = button.
  static const skipMode = 'playback_skip_mode';

  /// Automatic Up Next episodes in a row before «Вы ещё смотрите?»
  /// (PLAY-022), 0 = never; absent = 3.
  static const stillWatchingAfter = 'playback_still_watching_after';

  /// 'false' stops generating seek previews for videos without them
  /// (PLAY-009); absent = on.
  static const trickplayGenerate = 'playback_trickplay_generate';

  /// What the player may do with the TV (PLAY-AND-005): JSON of
  /// `DisplayMatchSettings` (`frame_rate`, `resolution`, `dynamic_range`);
  /// absent = defaults.
  static const displayMatch = 'playback_display_match';

  /// «Звук» (PLAY-AND-004): 'decode' always decodes to PCM; absent = auto
  /// (passthrough to a receiver that takes the format).
  static const audioOutputMode = 'playback_audio_output';

  /// Player of videos on Android (PLAY-AND-003): 'media3' plays them in
  /// Media3; absent = the standard player (media_kit).
  static const androidPlayer = 'playback_android_player';

  /// 'false' stops the daily update of the anime databases from GitHub
  /// (META-030); absent = on.
  static const animeDataUpdates = 'metadata_anime_data_updates';

  /// 'false' stops the translation of titles for the search (META-041);
  /// absent = on.
  static const titleTranslation = 'metadata_title_translation';

  /// Frames of unrecognised anime go to trace.moe (META-031): 'false' =
  /// the user turned it off, 'true' = turned on; absent = on (the default
  /// since META-042, ADR-0105). Before META-042 turning it off removed the
  /// value, so absent may also be an old «off»: nothing is sent before
  /// [animeFrameSearchNotice].
  static const animeFrameSearch = 'metadata_anime_frame_search';

  /// The opt-in LLM fallback of recognition (META-020): the mode
  /// (`AiFallbackMode` name; absent = off), the endpoint and model, and
  /// 'true' once the user agreed that file names go to the model. The key
  /// lives in the secure store (`SecureStore.aiKey`).
  static const aiMode = 'metadata_ai_mode';
  static const aiEndpoint = 'metadata_ai_endpoint';
  static const aiModel = 'metadata_ai_model';
  static const aiShareNames = 'metadata_ai_share_names';

  /// 'seen' once the user was told that frames go to trace.moe (META-042:
  /// the one-time home notice, or any change of the switch); absent = not
  /// yet, and no frame is sent. A stored 'true' of [animeFrameSearch] (an
  /// explicit consent before META-042) counts as seen.
  static const animeFrameSearchNotice = 'metadata_anime_frame_search_notice';

  /// Episode order of shows the user has not set one for (UI-016),
  /// an `EpisodeOrder` name; absent = TMDB.
  static const defaultEpisodeOrder = 'shows_default_episode_order';

  /// 'true' once the user picked the episode order of [show] on its page,
  /// so [defaultEpisodeOrder] no longer applies to it.
  static String showEpisodeOrderSet(String show) => 'show_order_set_$show';

  /// Metadata language (`en-US`, `ru-RU`); absent = the UI language.
  static const metadataLanguage = 'metadata_language';

  /// 'false' turns off gapless music playback (MUS-002); absent = on.
  static const musicGapless = 'music_gapless';

  /// ReplayGain mode of music (`off`, `track`, `album`, `auto`); absent =
  /// `auto`.
  static const musicReplayGain = 'music_replay_gain';

  /// MUS-009: `true` gives the audio device to music alone (Windows). Stays
  /// on this device: it is about its hardware.
  static const musicExclusive = 'music_exclusive';

  /// MUS-010: `true` sends DSD files to the DAC as DSD, with the exclusive
  /// output. About the hardware of this device, too.
  static const musicDsdToDac = 'music_dsd_to_dac';

  /// Size limit of the image cache in bytes (LIB-013); absent = default.
  static const imageCacheMaxBytes = 'image_cache_max_bytes';

  /// Subtitle style (PLAY-007), JSON of pa_player `SubtitleSettings`.
  static const subtitleSettings = 'subtitle_settings';

  /// 'true' once the first-run setup (UI-004) was finished or skipped.
  static const onboardingDone = 'onboarding_done';

  /// 'true' once the notice "passwords are in an encrypted file, the OS
  /// keychain does not work" was dismissed (CORE-007).
  static const secretFallbackNoticeShown = 'secret_fallback_notice_shown';

  /// How the user watches (UI-004), an `AppMode` name; absent = not asked.
  static const appMode = 'app_mode';

  /// The local profile of the first-run setup (UI-004), JSON of
  /// `LocalProfile`, for a library without profiles. On the Rust core it is
  /// moved into the default core profile (LIB-012) and removed.
  static const localProfile = 'local_profile';

  /// Profiles (UI-015): "who is watching?" at start (absent = on, `false`
  /// = off), App Lock and Search Lock (`true` = on), the wrong-PIN backoff
  /// (JSON `{failures, until}`), whether a profile hides the Streams
  /// section (`true`/`false`; absent = hidden for restricted profiles) and
  /// the search history of a profile other than the first ([syncId]).
  static const profilesPickerOnStart = 'profiles_picker_on_start';

  /// DSN-073: 'false' — a TV that wakes up does not ask who is watching.
  static const profilesAskOnWake = 'profiles_ask_on_wake';
  static const profilesAppLock = 'profiles_app_lock';
  static const profilesSearchLock = 'profiles_search_lock';
  static const profilesPinAttempts = 'profiles_pin_attempts';
  static String profileHideTwitch(String syncId) =>
      'profiles_hide_twitch_$syncId';

  /// PLAY-020: ids of the discs the banner has told about, while they are in
  /// the drive: of the server with the source [place], or `here`.
  static String discTold(String place) => 'disc_told_$place';

  /// BUG-761: what the server of the source [id] called itself last.
  static String serverSaid(String id) => 'server_said_$id';

  /// PLAY-020: the film found for the disc [id], JSON (`DiscFilm`).
  static String discFilm(String id) => 'disc_film_$id';

  /// UI-047: the profile is in the "just watch" mode (`true`; absent = off).
  static String profileJustWatch(String syncId) =>
      'profiles_just_watch_$syncId';

  /// DSN-018: «Учитывать мои просмотры» of the profile, `true` or `false`;
  /// absent: [recommendationsEnabled], and on without it. Never synced.
  static String profileRecommendations(String syncId) =>
      '${recommendationsEnabled}_$syncId';
  static String profileSearchHistory(String syncId) =>
      syncId == 'default' ? searchHistory : '${searchHistory}_$syncId';

  /// Twitch favourites kept on this device (TWI-013): JSON list of
  /// `TwitchFavorite`; order and filter of the favourites.
  static const twitchFavorites = 'twitch_favorites';
  static const twitchFavoritesSort = 'twitch_favorites_sort';
  static const twitchFavoritesFilter = 'twitch_favorites_filter';

  /// The signed-in Twitch user's name and avatar (TWI-032): JSON
  /// `TwitchAccountProfile`; no token.
  static const twitchAccountProfile = 'twitch_account_profile';

  /// Browse (TWI-034): the broadcast language of category pages (absent =
  /// the UI language, `*` = all languages) and the recent searches of the
  /// section (JSON list of strings, this device only).
  static const twitchBrowseLanguage = 'twitch_browse_language';
  static const twitchRecentSearches = 'twitch_recent_searches';

  /// DSN-033: what Home's «Продолжить просмотр» shows of a played VOD —
  /// title, channel, avatar, thumbnail, category, air date (JSON map by
  /// video id, the most recent 40, this device only). The core cache
  /// knows only VODs Helix listed; one played without a sign-in or by a
  /// link would show an empty card otherwise.
  static const twitchVodMeta = 'twitch_vod_meta';

  /// Offline downloads (NET-019): Wi-Fi only (`false` = also over mobile
  /// data; on by default).
  static const offlineWifiOnly = 'offline_wifi_only';

  /// UI-018 (ADR-0123): `1` once the default auto-cleanup («Delete
  /// watched» after [offlineDefaultCleanupDays]) was applied; it is applied
  /// once, a later choice of the user stays.
  static const offlineCleanupDefault = 'offline_cleanup_default';

  /// Background downloads (NET-019, ADR-0181): job ids Battery Saver
  /// paused while the app had no visible UI (a JSON list), resumed when it
  /// ends — also after the process was restarted.
  static const offlineHeldJobs = 'offline_held_jobs';

  /// "X is live" notifications (TWI-009): `false` = off; on by default.
  static const twitchLiveNotifications = 'twitch_live_notifications';

  /// «Сообщать о новых серверах в сети» (SRV-023): `false` = off; on by
  /// default. The desktop agent reads it from `preferences.json` too.
  static const serverNoticeAgent = 'server_notice_agent';

  /// Android: notifications were asked for once for new servers (SRV-023).
  static const serverNoticePermissionAsked = 'server_notice_permission_asked';

  /// Native Twitch player (TWI-014): the quality picked last (`source`,
  /// `audio_only` or a height like `720`) and the live latency mode
  /// (`low` or `stable`).
  static const twitchQuality = 'twitch_quality';
  static const twitchLatencyMode = 'twitch_latency_mode';

  /// «Догонять прямой эфир» in the native live player (TWI-048): `on`
  /// (default) or `off`.
  static const twitchAutoCatchUp = 'twitch_auto_catch_up';

  /// Width of the Twitch chat beside the video, logical pixels (TWI-016).
  static const twitchChatWidth = 'twitch_chat_width';

  /// Twitch file name templates (TWI-019), JSON `{folder, vod, live}`;
  /// the core keeps them in memory, the app applies them on start.
  static const twitchNameTemplates = 'twitch_name_templates';

  /// The ToS / personal-use warning of recordings was accepted (TWI-019).
  static const twitchRecordWarningAccepted = 'twitch_record_warning_accepted';

  /// Subtitle and audio tracks and delays remembered for a series
  /// (PLAY-007, PLAY-004), JSON of pa_player `TrackMemory`; [series] is the
  /// show id. Per profile: the default profile keeps the PLAY-007 key.
  static String subtitleSeries(String series, {String profile = 'default'}) =>
      profile == 'default'
      ? 'subtitle_series_$series'
      : 'track_series_${profile}_$series';

  /// Audio and subtitle languages, subtitle mode and SDH of a profile
  /// (PLAY-004), JSON of pa_player `TrackPolicy`.
  static String trackPolicy(String syncId) =>
      syncId == 'default' ? 'track_policy' : 'track_policy_$syncId';

  /// Sound processing of a profile (PLAY-004): downmix, LFE, Volume Boost;
  /// JSON of pa_player `AudioProcessing`.
  static String audioProcessing(String syncId) =>
      syncId == 'default' ? 'audio_processing' : 'audio_processing_$syncId';

  /// Music equalizer of a profile (MUS-015); JSON of pa_player
  /// `Equalizer`.
  static String musicEqualizer(String syncId) => 'music_equalizer_$syncId';
}

/// JSON file in the application support directory.
///
/// BUG-235: the file is written whole or not at all (a temporary file takes
/// its place), one write at a time; a file that cannot be read is kept as
/// `<path>.bad`.
class FilePreferences implements Preferences {
  FilePreferences(this.path);

  final String path;
  Future<Map<String, String>>? _loaded;

  /// The file is there but could not be read: the first write moves it away
  /// instead of replacing it.
  bool _damaged = false;

  /// The write in progress, and the one waiting for it.
  Future<void>? _running;
  Future<void>? _queued;

  Future<Map<String, String>> _load() => _loaded ??= _readFile();

  Future<Map<String, String>> _readFile() async {
    try {
      final f = File(path);
      if (await f.exists()) {
        _damaged = true;
        final data = jsonDecode(await _retry(f.readAsString));
        if (data is Map) {
          _damaged = false;
          return {
            for (final e in data.entries)
              if (e.value is String) '${e.key}': e.value as String,
          };
        }
        debugPrint('Preferences: $path is not a JSON object');
      }
    } catch (e) {
      debugPrint('Preferences: cannot read $path: $e');
    }
    return {};
  }

  @override
  Future<String?> read(String key) async => (await _load())[key];

  /// Completes when a file with this change is in place. Changes that come
  /// while a write runs go into one next write.
  @override
  Future<void> write(String key, String? value) async {
    final m = await _load();
    if (value == null) {
      m.remove(key);
    } else {
      m[key] = value;
    }
    await (_queued ??= _writeAfter(_running, m));
  }

  Future<void> _writeAfter(
    Future<void>? running,
    Map<String, String> values,
  ) async {
    await running;
    _queued = null;
    await (_running = _writeFile(jsonEncode(values)));
  }

  Future<void> _writeFile(String json) async {
    try {
      final f = File(path);
      await f.parent.create(recursive: true);
      final tmp = File('$path.tmp');
      await tmp.writeAsString(json, flush: true);
      if (_damaged) {
        await _retry(() => f.rename('$path.bad'));
        _damaged = false;
      }
      await _retry(() => tmp.rename(path));
    } catch (e) {
      debugPrint('Preferences: cannot write $path: $e');
    }
  }

  /// Windows refuses while another program (an antivirus, the notice agent)
  /// has the file open: tries again for a moment.
  static Future<T> _retry<T>(Future<T> Function() action) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await action();
      } on FileSystemException {
        if (attempt == 5) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 40 * attempt));
      }
    }
  }
}

class MemoryPreferences implements Preferences {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}
