// SPDX-License-Identifier: MPL-2.0

/// Kinolune player (release 0.1): video [PlayerScreen] and the music player
/// ([MusicPlayerController], [NowPlayingBar], [NowPlayingScreen]) on
/// media_kit / libmpv. Call [ensurePaPlayerInitialized] in `main()`.
library;

export 'src/book/book_player_controller.dart';
export 'src/engine/adaptive_buffer.dart';
export 'src/engine/apple_engine.dart';
export 'src/engine/audio_processing.dart';
export 'src/engine/audio_profile.dart';
export 'src/engine/android_exclusive_device.dart' show AndroidExclusiveDevice;
export 'src/engine/dsd_output.dart';
export 'src/engine/exclusive_device.dart' show LinuxExclusiveDevice;
export 'src/engine/media_kit_engine.dart'
    show
        MediaKitEngine,
        PlayerEngineUnavailable,
        debugPaPlayerInitError,
        ensurePaPlayerInitialized,
        paPlayerAvailable,
        paPlayerInitError;
export 'src/engine/music_engine_switch.dart';
export 'src/engine/pa_audio_engine.dart';
export 'src/engine/parts.dart'
    show partsUri, partsOf, edlScheme, partLengths, partSubtitlesUri;
export 'src/engine/playback_activity.dart';
export 'src/engine/level_tap.dart';
export 'src/engine/playback_error.dart';
export 'src/engine/playback_stats.dart';
export 'src/engine/player_engine.dart';
export 'src/engine/quality_governor.dart';
export 'src/engine/short_sound.dart';
export 'src/l10n/pa_player_strings.dart';
export 'src/live/live_controller.dart';
export 'src/live/live_options.dart';
export 'src/music/artwork.dart' show Artwork, CoverColour;
export 'src/music/audio_format.dart';
export 'src/music/lyrics.dart';
export 'src/music/lyrics_view.dart';
export 'src/music/mini_player.dart';
export 'src/music/music_player_controller.dart';
export 'src/music/music_queue.dart';
export 'src/music/now_playing_bar.dart';
export 'src/music/now_playing_screen.dart';
export 'src/music/playing_stage.dart';
export 'src/music/queue_panel.dart';
export 'src/play_request.dart';
export 'src/subtitles/languages.dart';
export 'src/subtitles/subtitle_overlay.dart';
export 'src/subtitles/subtitle_policy.dart';
export 'src/subtitles/subtitle_rendering.dart';
export 'src/subtitles/subtitle_search.dart';
export 'src/subtitles/subtitle_style.dart';
export 'src/system/audio_output.dart';
export 'src/system/audio_passthrough.dart';
export 'src/system/display_match.dart';
export 'src/system/loudness.dart';
export 'src/system/media_session.dart';
export 'src/system/music_session.dart';
export 'src/system/pcm_output.dart';
export 'src/system/phone_turn.dart';
export 'src/system/pip.dart';
export 'src/system/window_fullscreen.dart';
export 'src/tracks/track_policy.dart';
export 'src/trickplay.dart';
export 'src/ui/back_icon.dart';
export 'src/ui/focus_button.dart' show FocusIconButton;
export 'src/ui/player_glyphs.dart';
export 'src/ui/scroll_fade.dart';
export 'src/ui/scrubber.dart' show Scrubber;
export 'src/ui/min_tap_target.dart';
export 'src/ui/tokens.dart' show PaTokens, formatDuration;
export 'src/video/osd_controller.dart';
export 'src/video/osd_model.dart';
export 'src/video/screen_brightness.dart';
export 'src/video/sleep_timer.dart';
export 'src/video/sleep_timer_strings.dart';
export 'src/video/sleep_timer_widgets.dart';
export 'src/video/player_screen.dart';
export 'src/video/player_unavailable.dart';
export 'src/video/progress_reporter.dart';
export 'src/video/player_bar.dart';
export 'src/video/player_bar_strings.dart';
export 'src/video/track_panel_strings.dart';
export 'src/video/tv/tv_panel.dart' show TvChoose;
export 'src/video/up_next.dart';
