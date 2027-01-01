// SPDX-License-Identifier: MPL-2.0
//
// Single import point for playback (R01-PLAYER `pa_player`, media_kit).
// `show` keeps pa_player's own Artwork/PaTokens from clashing with the app's.

export 'package:pa_player/pa_player.dart'
    show
        PlayRequest,
        // MUS-003 the saved queue
        musicRequestFromJson,
        PlaybackChapter,
        PlayerScreen,
        PlayerScreenState,
        MusicPlayerController,
        // MUS-011 the own music engine and what is behind it
        ApplePcmOutput,
        MediaKitEngine,
        MusicCore,
        MusicEngineSwitch,
        PaAudioEngine,
        PcmSource,
        // MUS-018 audiobooks
        AudiobookRequest,
        BookPart,
        BookPlayerChapter,
        BookPlayerController,
        SleepTimer,
        NowPlayingBar,
        NowPlayingScreen,
        // DSN-030: the round focus buttons of the player (book player)
        FocusIconButton,
        // DSN-047 the player bar, also for casting and the update card
        PlayerBarHeight,
        PlayerBarLayout,
        PlayerBarRow,
        PlayerBarSurface,
        PlayerGlyph,
        ScrollFade,
        Scrubber,
        sideButton,
        transportButton,
        // MUS-005 Now Playing and the mini player
        AudioFormat,
        MiniPlayerStyle,
        MiniPlayerSurface,
        // MUS-003 queue and playlists
        QueueSource,
        SaveQueueCallback,
        PaPlayerStrings,
        PlayerEngine,
        PlayerEngineFactory,
        // PLAY-APL-014 films on our own Apple engine
        AppleEngine,
        UpNextItem,
        ensurePaPlayerInitialized,
        // SUB-023 the sound of an achievement
        playShortSound,
        // TWI-029 the Twitch embed's fullscreen on desktops
        nextViewerFillsWindow,
        setWindowFullscreen,
        windowFullscreen,
        ownsWindowFullscreen,
        closeWindowFullscreen,
        // PLAY-007 subtitles
        ExternalSubtitle,
        SubtitleAppearance,
        SubtitleBackground,
        SubtitleEdge,
        SubtitleFont,
        SubtitleMemory,
        // PLAY-004 track policy and sound processing
        AudioChoice,
        AudioProcessing,
        DownmixMode,
        LanguageMode,
        LanguagePreference,
        SdhPreference,
        SubtitleMode,
        TrackMemory,
        TrackPolicy,
        normalizeLanguage,
        ownLanguageName,
        SubtitleOverlay,
        SubtitleSettings,
        SystemCaptionStyle,
        // PLAY-006 subtitles drawn by libmpv (ASS styles, PGS, VobSub)
        SubtitleRenderOptions,
        // LIB-020 split movies as one timeline
        partsUri,
        // PLAY-009 seek previews
        TrickplayFrame,
        TrickplaySource,
        // PLAY-011 skip intro and credits
        SkipKind,
        SkipMode,
        SkipSegment,
        // UI-022 the Playback menu of macOS, UI-081 of iPadOS
        MediaSessionCommand,
        MediaSessionControls,
        MediaSessionKind,
        SystemMediaSession,
        // PLAY-DSK-005 the mini window and the other monitors
        SystemPip,
        // PKG-024 silent updates wait for playback
        PlaybackActivity,
        // PLAY-AND-005 auto frame rate and HDR on TV
        DisplayMatchSettings,
        DisplayMatcher,
        FrameRateMatch,
        // PLAY-AND-004 audio passthrough over HDMI
        AudioOutputMode,
        AudioPassthrough;
