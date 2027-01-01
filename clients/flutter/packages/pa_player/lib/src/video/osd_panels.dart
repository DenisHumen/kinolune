// SPDX-License-Identifier: MPL-2.0
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaAnimatedSize,
        PaEdgeLight,
        PaGlass,
        PaGlassLevel,
        PaMotion,
        PaSpectralEdge;

import '../engine/audio_processing.dart';
import '../engine/player_engine.dart';
import '../l10n/pa_player_strings.dart';
import '../l10n/track_names.dart';
import '../play_request.dart';
import '../subtitles/subtitle_search.dart';
import '../subtitles/subtitle_style.dart';
import '../trickplay.dart';
import '../ui/back_icon.dart';
import '../ui/focus_button.dart';
import '../ui/focus_look.dart';
import '../ui/min_tap_target.dart';
import '../ui/tokens.dart';
import 'osd_controller.dart';
import 'osd_model.dart';
import 'osd_overlays.dart' show OsdSidePanelLabels;
import 'player_bar_strings.dart';
import 'sleep_timer.dart';
import 'sleep_timer_strings.dart';
import 'sleep_timer_widgets.dart';
import 'track_panel_strings.dart';
import 'tv/tv_sheet.dart';

/// Playback speeds offered in the speed panel.
const List<double> kPlaybackSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// Subtitle file extensions shown in the file browser.
const Set<String> kSubtitleExtensions = {
  '.srt',
  '.ass',
  '.ssa',
  '.vtt',
  '.sub',
  '.sup',
  '.idx',
  '.smi',
  '.txt',
};

/// Whether the name of a file ends as a subtitle file's.
bool isSubtitleFileName(String name) {
  final dot = name.lastIndexOf('.');
  return dot > 0 &&
      kSubtitleExtensions.contains(name.substring(dot).toLowerCase());
}

/// The OSD panel: the Audio · Subtitles · Video tabs (UI-014), a subtitle
/// file or search, speed, zoom, chapters, info. Beside the picture, as a
/// bottom sheet or low in the corner of a TV ([placement]).
class OsdSidePanel extends StatelessWidget {
  const OsdSidePanel({
    super.key,
    required this.panel,
    required this.engine,
    required this.request,
    required this.osd,
    required this.onClose,
    this.onQuickMenu,
    this.tracks = true,
    this.onSelectSubtitle,
    this.drawnSubtitle,
    this.onSubtitleFile,
    this.onPickSubtitleFile,
    this.onSubtitleDelay,
    this.onSubtitleDownloaded,
    this.subtitleLanguages = const [],
    this.onSelectAudio,
    this.onAudioDelay,
    this.audioProcessing,
    this.onAudioProcessing,
    this.zoom,
    this.onZoom,
    this.pinchScale,
    this.onResetPinch,
    this.chapters = const [],
    this.onSeek,
    this.statsVisible,
    this.onStats,
    this.onExportStats,
    this.speeds = kPlaybackSpeeds,
    this.placement = OsdPanelPlacement.side,
    this.onSelectVideo,
    this.onSelectAngle,
    this.subtitleSettings,
    this.onSubtitleSettings,
    this.sleepTimer,
    this.sleepEndOfItem = true,
    this.sleepStillWatching = true,
  });

  /// The sleep timer panel (PLAY-022): the timer, whether «в конце серии»
  /// is offered, and whether the «Вы ещё смотрите?» setting is.
  final SleepTimerController? sleepTimer;
  final bool sleepEndOfItem;
  final bool sleepStillWatching;

  final OsdPanel panel;

  /// Where the panel opens: beside the picture, as a bottom sheet (phone)
  /// or low above the bar (TV).
  final OsdPanelPlacement placement;

  /// Picks a video stream (video tab); null: the engine cannot switch them,
  /// the tab only shows the stream.
  final Future<void> Function(MediaTrack track)? onSelectVideo;

  /// Plays another angle of a disc title ([PlayRequest.angles], PLAY-017).
  final Future<void> Function(String uri)? onSelectAngle;

  /// The subtitle style and its change (quick style in the subtitles tab,
  /// UI-014); without [onSubtitleSettings] the section is not shown.
  final ValueListenable<SubtitleSettings>? subtitleSettings;
  final ValueChanged<SubtitleSettings>? onSubtitleSettings;
  final PlayerEngine engine;
  final PlayRequest request;
  final OsdController osd;
  final VoidCallback onClose;

  /// Opens what the app has over any page of a TV (DSN-064).
  final VoidCallback? onQuickMenu;

  /// On the sheet of a TV: there are subtitles and sound to choose from. A
  /// stream has neither (DSN-072).
  final bool tracks;

  /// Picks a subtitle track (PlayerScreen remembers it for the series);
  /// default: straight to the engine.
  final Future<void> Function(MediaTrack track)? onSelectSubtitle;

  /// Subtitles that are a part of the video in a lower quality (SRV-031):
  /// shown as the chosen track, though the engine has none.
  final MediaTrack? drawnSubtitle;

  /// Loads a subtitle file picked in the browser.
  final Future<void> Function(String path)? onSubtitleFile;

  /// Opens the file window of the system instead of the browser.
  final VoidCallback? onPickSubtitleFile;

  /// Sets the subtitle delay (PlayerScreen remembers it for the series).
  final Future<void> Function(Duration delay)? onSubtitleDelay;

  /// Loads and selects a subtitle downloaded by «Найти субтитры»
  /// (PLAY-008); default: straight to the engine.
  final Future<void> Function(ExternalSubtitle subtitle)? onSubtitleDownloaded;

  /// The profile's subtitle languages, best first, for the search.
  final List<String> subtitleLanguages;

  /// Picks an audio track (PlayerScreen remembers it for the series);
  /// default: straight to the engine.
  final Future<void> Function(MediaTrack track)? onSelectAudio;

  /// Sets the audio delay (PLAY-004); null: no delay row (the engine
  /// cannot shift the sound).
  final Future<void> Function(Duration delay)? onAudioDelay;

  /// The profile's sound processing and its change (audio panel quick
  /// toggles, PLAY-004); null: no toggles.
  final ValueListenable<AudioProcessing>? audioProcessing;
  final ValueChanged<AudioProcessing>? onAudioProcessing;

  /// Zoom mode now and its setter (zoom panel).
  final ValueListenable<VideoZoom>? zoom;
  final ValueChanged<VideoZoom>? onZoom;

  /// Pinch zoom now and its reset (zoom panel).
  final ValueListenable<double>? pinchScale;
  final VoidCallback? onResetPinch;

  /// Chapters of the timeline (chapters panel) and the seek to one.
  final List<PlaybackChapter> chapters;
  final ValueChanged<Duration>? onSeek;

  /// Whether the stats overlay is shown, and its switch (info panel).
  final ValueListenable<bool>? statsVisible;
  final ValueChanged<bool>? onStats;

  /// «Сохранить отчёт» in the info panel (PLAY-010): the playback stats
  /// into a diagnostic report, in one press. Null: no such row (the app
  /// has no diagnostics).
  final VoidCallback? onExportStats;

  /// Rates of the speed panel.
  final List<double> speeds;

  /// Step of the delay buttons.
  static const delayStep = Duration(milliseconds: 100);

  /// Step of the audio delay buttons: lip sync needs finer steps.
  static const audioDelayStep = Duration(milliseconds: 50);

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    final tl = TrackPanelStrings.of(context);
    final title = switch (panel) {
      OsdPanel.settings => PlayerBarStrings.of(context).settings,
      OsdPanel.audio => l.audio,
      OsdPanel.subtitles => l.subtitles,
      OsdPanel.video => tl.tabVideo,
      OsdPanel.subtitleFile => l.subtitleFile,
      OsdPanel.subtitleSearch => SubtitleSearchStrings.of(
        context,
      ).findSubtitles,
      OsdPanel.speed => l.playbackSpeed,
      OsdPanel.zoom => l.zoom,
      OsdPanel.chapters => l.chapters,
      OsdPanel.info => l.info,
      OsdPanel.sleepTimer => SleepTimerStrings.of(context).sleepTimer,
      OsdPanel.none => '',
    };
    final size = MediaQuery.sizeOf(context);
    final close = FocusIconButton(
      key: const ValueKey('panel-close'),
      icon: Icons.close_rounded,
      tooltip: l.close,
      size: 40,
      onPressed: onClose,
    );
    final sheet = placement == OsdPanelPlacement.sheet;
    final tabs = sheet
        ? {
            if (tracks) ...{
              OsdPanel.subtitles: tl.tabSubtitles,
              OsdPanel.audio: tl.tabAudio,
            },
            if (chapters.length > 1) OsdPanel.chapters: l.chapters,
            OsdPanel.settings: PlayerBarStrings.of(context).more,
          }
        : {
            OsdPanel.audio: tl.tabAudio,
            OsdPanel.subtitles: tl.tabSubtitles,
            OsdPanel.video: tl.tabVideo,
          };
    final page =
        panel.isSubtitlePage ||
        panel.isSettingsPage ||
        (sheet && panel == OsdPanel.video);
    final header = tabs.containsKey(panel)
        ? Row(
            children: [
              Expanded(
                child: _TrackTabs(
                  current: panel,
                  labels: tabs,
                  strings: tl,
                  onSelect: osd.openPanel,
                ),
              ),
              close,
            ],
          )
        : Row(
            children: [
              if (page)
                FocusIconButton(
                  key: const ValueKey('panel-back'),
                  icon: paBackIcon,
                  tooltip: l.back,
                  size: 40,
                  onPressed: () => osd.openPanel(
                    panel.isSubtitlePage
                        ? OsdPanel.subtitles
                        : OsdPanel.settings,
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: page ? 6 : 14),
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: PaTokens.text,
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              close,
            ],
          );
    final body = KeyedSubtree(
      key: ValueKey('panel-${panel.name}'),
      child: panel == OsdPanel.subtitleSearch
          ? _MoreBelow(child: _subtitleSearch())
          : ValueListenableBuilder<EngineState>(
              valueListenable: engine.state,
              builder: (context, s, _) =>
                  (sheet ? _sheet(context, s, l, tl) : null) ??
                  _MoreBelow(
                    child: ListView(
                      // As tall as its rows, up to the room there is.
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      children: switch (panel) {
                        OsdPanel.settings => _settings(context, s, l),
                        OsdPanel.audio => _audio(s, l),
                        OsdPanel.subtitles => _subtitles(context, s, l, tl),
                        OsdPanel.video => _video(s, l, tl),
                        OsdPanel.speed => _speed(s, l),
                        OsdPanel.zoom => _zoom(l),
                        OsdPanel.chapters => _chapters(s, l),
                        OsdPanel.info => [
                          if (statsVisible != null && onStats != null)
                            ValueListenableBuilder<bool>(
                              valueListenable: statsVisible!,
                              builder: (context, on, _) => FocusListRow(
                                key: const ValueKey('info-stats'),
                                title: l.showStatistics,
                                leading: const Icon(Icons.query_stats_rounded),
                                toggled: on,
                                autofocus: true,
                                onPressed: () => onStats!(!on),
                              ),
                            ),
                          if (onExportStats != null)
                            FocusListRow(
                              key: const ValueKey('info-stats-export'),
                              title: l.exportStats,
                              leading: const Icon(Icons.save_alt_rounded),
                              onPressed: onExportStats!,
                            ),
                          ..._info(s, l),
                        ],
                        OsdPanel.subtitleFile => [
                          SubtitleFileBrowser(
                            startDir: localFolderOf(request.uri),
                            onPicked: (path) {
                              final add = onSubtitleFile;
                              add != null
                                  ? add(path)
                                  : engine.addExternalSubtitle(path);
                              onClose();
                            },
                          ),
                        ],
                        OsdPanel.sleepTimer => [
                          if (sleepTimer != null)
                            SleepTimerMenu(
                              controller: sleepTimer!,
                              endOfItem: sleepEndOfItem,
                              stillWatching: sleepStillWatching,
                              onPicked: onClose,
                            ),
                        ],
                        OsdPanel.subtitleSearch || OsdPanel.none => const [],
                      },
                    ),
                  ),
            ),
    );
    final still = MediaQuery.of(context).disableAnimations;
    final content = FocusScope(
      autofocus: true,
      child: PaAnimatedSize(
        // Another page of the panel: it grows or draws in with its edge
        // where the button is.
        duration: still ? Duration.zero : const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (placement == OsdPanelPlacement.bottom)
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: PaTokens.track,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            header,
            const SizedBox(height: 8),
            Flexible(child: body),
          ],
        ),
      ),
    );
    // DSN-030: the panels are liquid glass (PaGlass): regular beside the
    // picture; thick — a blur strong enough to hide the OSD controls and
    // the title under it — for the phone sheet and the TV panel. Without
    // blur (weak device, «Reduce transparency») PaGlass is opaque.
    // DSN-054: a panel is as tall as what it holds and comes out of the
    // button that opened it: the gear on the bar.
    return switch (placement) {
      OsdPanelPlacement.side => Container(
        key: const ValueKey('osd-panel'),
        // Fits a phone in portrait (360 px wide) next to the margins.
        width: size.width < 428 ? size.width - 48 : 380,
        // DSN-047: above the player bar where there is room.
        margin: EdgeInsets.fromLTRB(24, 24, 24, size.height < 600 ? 24 : 152),
        child: _OutOf(
          button: const Alignment(.5, 1),
          child: PaGlass(
            level: PaGlassLevel.regular,
            borderRadius: BorderRadius.circular(PaTokens.panelRadius),
            padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
            child: content,
          ),
        ),
      ),
      // A phone: a sheet from the bottom edge, in reach of the thumb;
      // swiping it down closes it.
      // A screen reader stays in it (BUG-435).
      OsdPanelPlacement.bottom => BlockSemantics(
        child: GestureDetector(
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) > 300) onClose();
          },
          child: Container(
            key: const ValueKey('osd-panel'),
            width: size.width > 640 ? 640 : size.width,
            constraints: BoxConstraints(
              maxHeight: size.height * (size.height < 500 ? 0.85 : 0.6),
            ),
            child: _OutOf(
              child: PaGlass(
                level: PaGlassLevel.thick,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(PaTokens.panelRadius),
                ),
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: SafeArea(top: false, child: content),
              ),
            ),
          ),
        ),
      ),
      // DSN-068: along the lower edge of a TV, in the place of the panel.
      OsdPanelPlacement.sheet => Container(
        key: const ValueKey('osd-panel'),
        width: size.width * (1760 / 1920),
        margin: EdgeInsets.only(bottom: size.height * (60 / 1080)),
        constraints: BoxConstraints(maxHeight: size.height * .62),
        child: _OutOf(
          child: PaGlass(
            level: PaGlassLevel.thick,
            borderRadius: BorderRadius.circular(16),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: content,
          ),
        ),
      ),
      // A TV: low above the bar, over the buttons that open it; the middle
      // of the picture, where the faces are, stays free.
      OsdPanelPlacement.corner => Container(
        key: const ValueKey('osd-panel'),
        width: (size.width * .46).clamp(320.0, 560.0),
        margin: EdgeInsets.fromLTRB(
          size.width * .05,
          20,
          0,
          size.height * .04 + 152,
        ),
        child: _OutOf(
          button: const Alignment(-.5, 1),
          child: PaGlass(
            level: PaGlassLevel.thick,
            borderRadius: BorderRadius.circular(PaTokens.panelRadius),
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
            child: content,
          ),
        ),
      ),
    };
  }

  /// What the sheet of a TV shows (DSN-068): the choices in a row of tiles,
  /// under them what to adjust while the film goes on. Null: a page of its
  /// own (a file, the search, the timer, the details), a list as elsewhere.
  Widget? _sheet(
    BuildContext context,
    EngineState s,
    PaPlayerStrings l,
    TrackPanelStrings tl,
  ) {
    Widget sheet(List<FocusListRow> rows, [List<Widget> adjust = const []]) =>
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (rows.isNotEmpty) TvSheetTiles(rows: rows),
            if (adjust.isNotEmpty) ...[
              const SizedBox(height: 4),
              TvSheetControls(children: adjust),
            ],
          ],
        );
    switch (panel) {
      case OsdPanel.subtitles:
        final style = subtitleSettings;
        final change = onSubtitleSettings;
        final delay = _Stepper(
          lessKey: const ValueKey('sub-delay-earlier'),
          valueKey: const ValueKey('sub-delay-value'),
          moreKey: const ValueKey('sub-delay-later'),
          label: l.subtitleDelay,
          value: PlayerBarStrings.of(context).shift(s.subtitleDelay),
          lessTooltip: l.subtitlesEarlier,
          moreTooltip: l.subtitlesLater,
          onLess: () => _setDelay(s.subtitleDelay - delayStep),
          onMore: () => _setDelay(s.subtitleDelay + delayStep),
        );
        final more = _subtitleSources(context, l);
        final rows = _subtitleChoices(s, l);
        if (style == null || change == null) {
          return sheet(rows, [delay, ...more]);
        }
        return ValueListenableBuilder<SubtitleSettings>(
          valueListenable: style,
          builder: (context, st, _) {
            // The caption of the section is for a list.
            final [_, size, ...rest] = _subtitleStyle(st, change, tl);
            return sheet(rows, [size, delay, ...more, ...rest]);
          },
        );
      case OsdPanel.audio:
        final set = onAudioDelay;
        final processing = audioProcessing;
        final change = onAudioProcessing;
        final rows = _audioChoices(s, l);
        final delay = [
          if (rows.isEmpty) _Empty(l.noAudioTracks),
          if (set != null)
            _Stepper(
              lessKey: const ValueKey('audio-delay-earlier'),
              valueKey: const ValueKey('audio-delay-value'),
              moreKey: const ValueKey('audio-delay-later'),
              label: l.audioDelay,
              value: PlayerBarStrings.of(
                context,
              ).shift(s.audioDelay, digits: 2),
              lessTooltip: l.soundEarlier,
              moreTooltip: l.soundLater,
              onLess: () => set(s.audioDelay - audioDelayStep),
              onMore: () => set(s.audioDelay + audioDelayStep),
            ),
        ];
        if (processing == null || change == null) return sheet(rows, delay);
        return ValueListenableBuilder<AudioProcessing>(
          valueListenable: processing,
          builder: (context, a, _) => sheet(rows, [
            ...delay,
            _Stepper(
              lessKey: const ValueKey('audio-boost-less'),
              valueKey: const ValueKey('audio-boost-value'),
              moreKey: const ValueKey('audio-boost-more'),
              label: l.volumeBoost,
              value: l.percent(a.clampedBoost),
              lessTooltip: l.volumeBoostLess,
              moreTooltip: l.volumeBoostMore,
              onLess: a.clampedBoost <= AudioProcessing.minBoost
                  ? null
                  : () => change(a.copyWith(boost: a.stepBoost(up: false))),
              onMore: a.clampedBoost >= AudioProcessing.maxBoost
                  ? null
                  : () => change(a.copyWith(boost: a.stepBoost(up: true))),
            ),
            ..._audioToggles(a, change, l).whereType<FocusListRow>(),
          ]),
        );
      case OsdPanel.chapters:
        return sheet(_chapters(s, l));
      case OsdPanel.speed:
        return sheet(_speed(s, l));
      case OsdPanel.zoom when zoom != null:
        return ValueListenableBuilder<VideoZoom>(
          valueListenable: zoom!,
          builder: (context, now, _) => sheet(_zoomChoices(now, l)),
        );
      case OsdPanel.settings:
        return sheet(_settings(context, s, l));
      default:
        return null;
    }
  }

  /// What the gear of the bar opens (DSN-047): a row for each page, with
  /// what is set now, so nobody has to open a page to read it.
  List<FocusListRow> _settings(
    BuildContext context,
    EngineState s,
    PaPlayerStrings l,
  ) {
    final sleep = sleepTimer;
    final left = sleep?.remaining;
    // The sheet of a TV has the sound among its tabs, but not the picture.
    final sheet = placement == OsdPanelPlacement.sheet;
    FocusListRow row(
      Key key,
      IconData icon,
      String title,
      String? value,
      OsdPanel page, {
      bool autofocus = false,
    }) => FocusListRow(
      key: key,
      title: title,
      value: value,
      leading: Icon(icon),
      trailing: const Icon(Icons.chevron_right_rounded),
      autofocus: autofocus,
      onPressed: () => osd.openPanel(page),
    );
    return [
      if (!sheet)
        row(
          const ValueKey('osd-audio'),
          Icons.graphic_eq_rounded,
          l.audio,
          // A file without sound has only the engine's «auto» (BUG-480).
          s.audioTracks.any((t) => t.id == s.audioTrack?.id)
              ? l.trackLabel(s.audioTrack!)
              : null,
          OsdPanel.audio,
          autofocus: true,
        ),
      row(
        const ValueKey('osd-speed'),
        Icons.speed_rounded,
        // The cards of a TV are narrow, and the icon says the rest.
        sheet ? l.speed : l.playbackSpeed,
        l.times(s.rate),
        OsdPanel.speed,
        autofocus: sheet,
      ),
      if (sheet && (s.videoTracks.length > 1 || request.angles.length > 1))
        row(
          const ValueKey('osd-video'),
          Icons.movie_outlined,
          TrackPanelStrings.of(context).tabVideo,
          null,
          OsdPanel.video,
        ),
      row(
        const ValueKey('osd-zoom'),
        Icons.aspect_ratio_rounded,
        l.zoom,
        zoom == null ? null : zoomLabel(zoom!.value, l),
        OsdPanel.zoom,
      ),
      if (sleep != null)
        row(
          const ValueKey('osd-sleep'),
          sleep.active ? Icons.bedtime_rounded : Icons.bedtime_outlined,
          SleepTimerStrings.of(context).sleepTimer,
          sleep.active && left != null ? formatSleepRemaining(left) : null,
          OsdPanel.sleepTimer,
        ),
      row(
        const ValueKey('osd-info'),
        Icons.info_outline_rounded,
        l.info,
        null,
        OsdPanel.info,
      ),
      if (sheet && onQuickMenu != null)
        FocusListRow(
          key: const ValueKey('osd-quick-menu'),
          title: TrackPanelStrings.of(context).quickMenu,
          leading: const Icon(Icons.tune_rounded),
          onPressed: () {
            onClose();
            onQuickMenu!();
          },
        ),
    ];
  }

  /// The name of the track says [tag] already: once is enough.
  static bool _named(MediaTrack t, String tag) =>
      t.title?.toLowerCase().contains(tag.toLowerCase()) ?? false;

  static String? _audioTags(MediaTrack t, PaPlayerStrings l) {
    final tags = [
      ?l.channelsLabel(t.channels),
      if (t.commentary && !_named(t, l.commentaryTrack)) l.commentaryTrack,
      if (t.audioDescription) l.audioDescriptionTrack,
      if (t.external) l.externalFile,
      ?trackCodecName(t.codec),
    ];
    return tags.isEmpty ? null : tags.join(' · ');
  }

  List<FocusListRow> _audioChoices(EngineState s, PaPlayerStrings l) => [
    for (final t in s.audioTracks)
      FocusListRow(
        key: ValueKey('audio-${t.id}'),
        title: l.trackLabel(t),
        subtitle: _audioTags(t, l),
        selected: t == s.audioTrack,
        autofocus: t == s.audioTrack,
        onPressed: () {
          final select = onSelectAudio;
          select != null ? select(t) : engine.setAudioTrack(t);
          onClose();
        },
      ),
  ];

  List<Widget> _audio(EngineState s, PaPlayerStrings l) {
    final processing = audioProcessing;
    final change = onAudioProcessing;
    return [
      if (s.audioTracks.isEmpty) _Empty(l.noAudioTracks),
      ..._audioChoices(s, l),
      if (onAudioDelay != null) ..._audioDelay(s.audioDelay, l),
      if (processing != null && change != null)
        ValueListenableBuilder<AudioProcessing>(
          valueListenable: processing,
          builder: (context, a, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _audioToggles(a, change, l),
          ),
        ),
    ];
  }

  List<Widget> _audioDelay(Duration delay, PaPlayerStrings l) {
    final set = onAudioDelay!;
    return [
      _Caption(l.audioDelay),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          children: [
            FocusIconButton(
              key: const ValueKey('audio-delay-earlier'),
              icon: Icons.remove_rounded,
              tooltip: l.soundEarlier,
              size: 44,
              onPressed: () => set(delay - audioDelayStep),
            ),
            Expanded(
              child: Text(
                l.audioDelayLabel(delay),
                key: const ValueKey('audio-delay-value'),
                textAlign: TextAlign.center,
                style: TextStyle(color: PaTokens.text, fontSize: 15),
              ),
            ),
            FocusIconButton(
              key: const ValueKey('audio-delay-later'),
              icon: Icons.add_rounded,
              tooltip: l.soundLater,
              size: 44,
              onPressed: () => set(delay + audioDelayStep),
            ),
          ],
        ),
      ),
      if (delay != Duration.zero)
        FocusListRow(
          key: const ValueKey('audio-delay-reset'),
          title: l.resetDelay,
          leading: const Icon(Icons.restart_alt_rounded),
          onPressed: () => set(Duration.zero),
        ),
    ];
  }

  List<Widget> _audioToggles(
    AudioProcessing a,
    ValueChanged<AudioProcessing> change,
    PaPlayerStrings l,
  ) {
    final stereo = a.downmix == DownmixMode.stereo;
    final boost = a.clampedBoost;
    return [
      const SizedBox(height: 8),
      FocusListRow(
        key: const ValueKey('audio-downmix'),
        title: l.stereoDownmix,
        leading: const Icon(Icons.headphones_rounded),
        toggled: stereo,
        onPressed: () => change(
          a.copyWith(downmix: stereo ? DownmixMode.auto : DownmixMode.stereo),
        ),
      ),
      FocusListRow(
        key: const ValueKey('audio-lfe'),
        title: l.lfeToStereo,
        leading: const Icon(Icons.speaker_rounded),
        toggled: a.lfeToStereo,
        onPressed: () => change(a.copyWith(lfeToStereo: !a.lfeToStereo)),
      ),
      FocusListRow(
        key: const ValueKey('audio-normalize'),
        title: l.normalizeDownmix,
        leading: const Icon(Icons.compress_rounded),
        toggled: a.normalizeDownmix,
        onPressed: () =>
            change(a.copyWith(normalizeDownmix: !a.normalizeDownmix)),
      ),
      _Caption(l.volumeBoost),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          children: [
            FocusIconButton(
              key: const ValueKey('audio-boost-less'),
              icon: Icons.remove_rounded,
              tooltip: l.volumeBoostLess,
              size: 44,
              onPressed: boost <= AudioProcessing.minBoost
                  ? null
                  : () => change(a.copyWith(boost: a.stepBoost(up: false))),
            ),
            Expanded(
              child: Text(
                l.percent(boost),
                key: const ValueKey('audio-boost-value'),
                textAlign: TextAlign.center,
                style: TextStyle(color: PaTokens.text, fontSize: 15),
              ),
            ),
            FocusIconButton(
              key: const ValueKey('audio-boost-more'),
              icon: Icons.add_rounded,
              tooltip: l.volumeBoostMore,
              size: 44,
              onPressed: boost >= AudioProcessing.maxBoost
                  ? null
                  : () => change(a.copyWith(boost: a.stepBoost(up: true))),
            ),
          ],
        ),
      ),
    ];
  }

  void _selectSubtitle(MediaTrack t) {
    final select = onSelectSubtitle;
    select != null ? select(t) : engine.setSubtitleTrack(t);
  }

  void _setDelay(Duration d) {
    final set = onSubtitleDelay;
    set != null ? set(d) : engine.setSubtitleDelay(d);
  }

  static String? _tags(MediaTrack t, PaPlayerStrings l) {
    final tags = [
      if (t.forced && !_named(t, l.forcedTrack)) l.forcedTrack,
      if (t.hearingImpaired && !_named(t, l.sdhTrack)) l.sdhTrack,
      if (t.external) l.externalFile,
      ?trackCodecName(t.codec),
    ];
    return tags.isEmpty ? null : tags.join(' · ');
  }

  List<FocusListRow> _subtitleChoices(EngineState s, PaPlayerStrings l) {
    final chosen = drawnSubtitle ?? s.subtitleTrack;
    final off = chosen == null || chosen.isOff;
    return [
      FocusListRow(
        key: const ValueKey('sub-off'),
        title: l.off,
        selected: off,
        autofocus: off,
        onPressed: () {
          _selectSubtitle(MediaTrack.off);
          onClose();
        },
      ),
      for (final t in [?drawnSubtitle, ...s.subtitleTracks])
        FocusListRow(
          key: ValueKey('sub-${t.id}'),
          title: l.trackLabel(t),
          subtitle: _tags(t, l),
          selected: t == chosen,
          autofocus: t == chosen,
          onPressed: () {
            _selectSubtitle(t);
            onClose();
          },
        ),
    ];
  }

  /// Subtitles from elsewhere.
  List<FocusListRow> _subtitleSources(
    BuildContext context,
    PaPlayerStrings l,
  ) => [
    if (request.subtitleSearch != null)
      FocusListRow(
        key: const ValueKey('sub-search'),
        title: SubtitleSearchStrings.of(context).findSubtitles,
        leading: const Icon(Icons.travel_explore_rounded),
        onPressed: () => osd.openPanel(OsdPanel.subtitleSearch),
      ),
    FocusListRow(
      key: const ValueKey('sub-file'),
      title: l.loadFromFile,
      leading: const Icon(Icons.folder_open_rounded),
      onPressed:
          onPickSubtitleFile ?? () => osd.openPanel(OsdPanel.subtitleFile),
    ),
  ];

  List<Widget> _subtitles(
    BuildContext context,
    EngineState s,
    PaPlayerStrings l,
    TrackPanelStrings tl,
  ) {
    final delay = s.subtitleDelay;
    return [
      ..._subtitleChoices(s, l),
      _Caption(l.subtitleDelay),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          children: [
            FocusIconButton(
              key: const ValueKey('sub-delay-earlier'),
              icon: Icons.remove_rounded,
              tooltip: l.subtitlesEarlier,
              size: 44,
              onPressed: () => _setDelay(delay - delayStep),
            ),
            Expanded(
              child: Text(
                l.delayLabel(delay),
                key: const ValueKey('sub-delay-value'),
                textAlign: TextAlign.center,
                style: TextStyle(color: PaTokens.text, fontSize: 15),
              ),
            ),
            FocusIconButton(
              key: const ValueKey('sub-delay-later'),
              icon: Icons.add_rounded,
              tooltip: l.subtitlesLater,
              size: 44,
              onPressed: () => _setDelay(delay + delayStep),
            ),
          ],
        ),
      ),
      if (delay != Duration.zero)
        FocusListRow(
          key: const ValueKey('sub-delay-reset'),
          title: l.resetDelay,
          leading: const Icon(Icons.restart_alt_rounded),
          onPressed: () => _setDelay(Duration.zero),
        ),
      ..._subtitleSources(context, l),
      if (subtitleSettings != null && onSubtitleSettings != null)
        ValueListenableBuilder<SubtitleSettings>(
          valueListenable: subtitleSettings!,
          builder: (context, st, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _subtitleStyle(st, onSubtitleSettings!, tl),
          ),
        ),
    ];
  }

  /// Quick subtitle style (UI-014): size, height and background, the
  /// changes people make while watching. The rest stays in Settings →
  /// Subtitles. Size and background leave the system style (the system
  /// has its own); the height applies to both.
  List<Widget> _subtitleStyle(
    SubtitleSettings st,
    ValueChanged<SubtitleSettings> change,
    TrackPanelStrings tl,
  ) {
    const scales = SubtitleSettings.scales;
    var i = scales.indexOf(st.scale);
    if (i < 0) i = scales.indexOf(1.0);
    final own = !st.useSystemStyle;
    void size(int step) {
      // From the system style the first step starts at the normal size.
      final next = own ? (i + step).clamp(0, scales.length - 1) : i;
      change(st.copyWith(useSystemStyle: false, scale: scales[next]));
    }

    const backgrounds = SubtitleBackground.values;
    final bg = own ? st.background : null;
    return [
      _Caption(tl.subtitleStyle),
      _Stepper(
        lessKey: const ValueKey('sub-size-less'),
        valueKey: const ValueKey('sub-size-value'),
        moreKey: const ValueKey('sub-size-more'),
        label: tl.textSize,
        value: own ? tl.percent(st.scale * 100) : tl.systemSize,
        lessTooltip: tl.smaller,
        moreTooltip: tl.larger,
        onLess: own && i == 0 ? null : () => size(-1),
        onMore: own && i == scales.length - 1 ? null : () => size(1),
      ),
      _Stepper(
        lessKey: const ValueKey('sub-height-less'),
        valueKey: const ValueKey('sub-height-value'),
        moreKey: const ValueKey('sub-height-more'),
        label: tl.height,
        value: tl.percent(st.position * 100),
        lessTooltip: tl.lower,
        moreTooltip: tl.higher,
        onLess: st.position <= SubtitleSettings.minPosition
            ? null
            : () => change(
                st.copyWith(
                  position: st.position - SubtitleSettings.positionStep,
                ),
              ),
        onMore: st.position >= SubtitleSettings.maxPosition - 1e-9
            ? null
            : () => change(
                st.copyWith(
                  position: st.position + SubtitleSettings.positionStep,
                ),
              ),
      ),
      FocusListRow(
        key: const ValueKey('sub-background'),
        title: tl.background(bg),
        leading: const Icon(Icons.format_color_fill_rounded),
        onPressed: () => change(
          st.copyWith(
            useSystemStyle: false,
            background: bg == null
                ? SubtitleBackground.none
                : backgrounds[(bg.index + 1) % backgrounds.length],
          ),
        ),
      ),
    ];
  }

  /// Video tab (UI-014): the video streams when a file has several, the
  /// stream playing, and the zoom modes.
  List<Widget> _video(EngineState s, PaPlayerStrings l, TrackPanelStrings tl) {
    final tracks = s.videoTracks;
    final select = onSelectVideo;
    final current = s.videoTrack ?? tracks.firstOrNull;
    final choose = tracks.length > 1 && select != null;
    return [
      _Caption(tl.videoTrack),
      if (choose)
        for (final t in tracks)
          FocusListRow(
            key: ValueKey('video-${t.id}'),
            title: tl.videoLabel(t),
            selected: t == current,
            autofocus: t == current,
            onPressed: () {
              select(t);
              onClose();
            },
          )
      else
        Padding(
          key: const ValueKey('video-current'),
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
          child: Text(
            current != null
                ? tl.videoLabel(current)
                : s.videoWidth != null && s.videoHeight != null
                ? '${s.videoWidth}×${s.videoHeight}'
                : tl.noVideoInfo,
            style: TextStyle(color: PaTokens.text, fontSize: 15),
          ),
        ),
      ..._angles(tl),
      if (zoom != null) ...[_Caption(l.zoom), ..._zoom(l, autofocus: !choose)],
    ];
  }

  /// Angles of a disc title (PLAY-017), when it has several.
  List<Widget> _angles(TrackPanelStrings tl) {
    final angles = request.angles;
    final select = onSelectAngle;
    if (angles.length < 2 || select == null) return const [];
    return [
      _Caption(tl.angle),
      for (var i = 0; i < angles.length; i++)
        FocusListRow(
          key: ValueKey('angle-$i'),
          title: tl.angleLabel(i + 1),
          selected: angles[i] == request.uri,
          onPressed: () {
            select(angles[i]);
            onClose();
          },
        ),
    ];
  }

  Widget _subtitleSearch() {
    final search = request.subtitleSearch;
    if (search == null) return const SizedBox.shrink();
    return SubtitleSearchView(
      key: ValueKey('subsearch-${request.uri}'),
      search: search,
      languages: subtitleLanguages,
      onDownloaded: (sub) async {
        final add = onSubtitleDownloaded;
        await (add != null ? add(sub) : engine.addSubtitle(sub, select: true));
        onClose();
      },
    );
  }

  List<FocusListRow> _speed(EngineState s, PaPlayerStrings l) => [
    for (final r in speeds)
      FocusListRow(
        key: ValueKey('speed-$r'),
        title: r == 1.0 ? l.normalSpeed : l.times(r),
        selected: (s.rate - r).abs() < 0.001,
        autofocus: (s.rate - r).abs() < 0.001,
        onPressed: () {
          engine.setRate(r);
          onClose();
        },
      ),
  ];

  /// Name of a zoom mode in the zoom panel.
  static String zoomLabel(VideoZoom z, PaPlayerStrings l) =>
      OsdSidePanelLabels.zoom(z, l);

  List<FocusListRow> _zoomChoices(
    VideoZoom current,
    PaPlayerStrings l, {
    bool autofocus = true,
  }) => [
    for (final z in VideoZoom.values)
      FocusListRow(
        key: ValueKey('zoom-${z.name}'),
        title: zoomLabel(z, l),
        selected: z == current,
        autofocus: autofocus && z == current,
        onPressed: () {
          onZoom?.call(z);
          onClose();
        },
      ),
  ];

  List<Widget> _zoom(PaPlayerStrings l, {bool autofocus = true}) {
    final zoom = this.zoom;
    if (zoom == null) return const [];
    return [
      ValueListenableBuilder<VideoZoom>(
        valueListenable: zoom,
        builder: (context, current, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [..._zoomChoices(current, l, autofocus: autofocus)],
        ),
      ),
      if (pinchScale != null)
        ValueListenableBuilder<double>(
          valueListenable: pinchScale!,
          builder: (context, scale, _) => scale > 1.001
              ? FocusListRow(
                  key: const ValueKey('zoom-reset-pinch'),
                  title:
                      '${l.resetPinch} (${l.times((scale * 10).round() / 10)})',
                  leading: const Icon(Icons.zoom_out_map_rounded),
                  onPressed: () {
                    onResetPinch?.call();
                    onClose();
                  },
                )
              : const SizedBox.shrink(),
        ),
    ];
  }

  List<FocusListRow> _chapters(EngineState s, PaPlayerStrings l) {
    final current = chapterIndexAt(chapters, s.position);
    return [
      for (var i = 0; i < chapters.length; i++)
        FocusListRow(
          key: ValueKey('chapter-$i'),
          title: chapterTitle(chapters, i, l),
          subtitle: formatDuration(chapters[i].start),
          leading: request.trickplay == null
              ? null
              : _ChapterFrame(
                  key: ValueKey('chapter-frame-$i'),
                  source: request.trickplay!,
                  at: chapters[i].start,
                ),
          selected: i == current,
          autofocus: i == current || (current < 0 && i == 0),
          onPressed: () {
            onSeek?.call(chapters[i].start);
            onClose();
          },
        ),
    ];
  }

  List<Widget> _info(EngineState s, PaPlayerStrings l) {
    final rows = <String, String>{
      l.infoTitle: request.title,
      l.infoPosition: '${_fmt(s.position)} / ${_fmt(s.duration)}',
      l.speed: l.times(s.rate),
      if (s.audioTrack != null) l.audio: l.trackLabel(s.audioTrack!),
      if (s.subtitleTrack != null) l.subtitles: l.trackLabel(s.subtitleTrack!),
      for (final e in s.info.entries) l.engineInfoKey(e.key): e.value,
    };
    return [
      for (final e in rows.entries)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 120,
                child: Text(
                  e.key,
                  style: TextStyle(color: PaTokens.textSecondary, fontSize: 14),
                ),
              ),
              Expanded(
                child: Text(
                  e.value,
                  style: TextStyle(color: PaTokens.text, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
    ];
  }

  static String _fmt(Duration d) => formatDuration(d);
}

/// The folder of a played local file, where «Load from file…» starts; null
/// for a network address. BUG-143: on Windows the player gets `C:/…` or
/// `C:\…`, and the browser opened the home folder instead.
String? localFolderOf(String uri) {
  if (uri.startsWith('file://')) {
    return File(Uri.parse(uri).toFilePath()).parent.path;
  }
  final local =
      uri.startsWith('/') || RegExp(r'^([A-Za-z]:[\\/]|\\\\)').hasMatch(uri);
  return local ? File(uri).parent.path : null;
}

/// Title of chapter [i] of [chapters], or "Chapter N" without one.
String chapterTitle(List<PlaybackChapter> chapters, int i, PaPlayerStrings l) {
  final t = chapters[i].title;
  return t == null || t.isEmpty ? l.chapterNumber(i + 1) : t;
}

/// The picture of a chapter: the preview of its first moments (the same
/// frames as over the timeline). A quiet dark tile until it is there.
class _ChapterFrame extends StatefulWidget {
  const _ChapterFrame({super.key, required this.source, required this.at});

  final TrickplaySource source;
  final Duration at;

  @override
  State<_ChapterFrame> createState() => _ChapterFrameState();
}

class _ChapterFrameState extends State<_ChapterFrame> {
  late TrickplayLoader _loader;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(_ChapterFrame old) {
    super.didUpdateWidget(old);
    if (identical(old.source, widget.source) && old.at == widget.at) return;
    _loader.dispose();
    _ask();
  }

  // A chapter opens on black more often than not: a little into it.
  void _ask() =>
      _loader = TrickplayLoader(widget.source)
        ..request(widget.at + const Duration(seconds: 4));

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 72,
        height: 40,
        child: ColoredBox(
          color: PaTokens.text.withValues(alpha: .08),
          child: ListenableBuilder(
            listenable: _loader,
            builder: (context, _) => switch ((_loader.image, _loader.frame)) {
              (final image?, final frame?) => TrickplayImage(
                image: image,
                frame: frame,
              ),
              _ => const SizedBox.expand(),
            },
          ),
        ),
      ),
    ),
  );
}

/// A panel comes out of the [button] that opened it: small beside it, then
/// its full size. Without one (a phone) it rises from the edge. The glass is
/// never faded: a lens in a layer that is still clear sees nothing. Reduce
/// Motion: it is there at once.
class _OutOf extends StatelessWidget {
  const _OutOf({this.button, required this.child});

  final Alignment? button;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.of(context).disableAnimations) return child;
    final button = this.button;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => button == null
          ? Transform.translate(
              offset: Offset(
                0,
                (1 - t) * MediaQuery.sizeOf(context).height * .6,
              ),
              child: child,
            )
          : Transform.scale(
              scale: .3 + .7 * t,
              alignment: button,
              child: child,
            ),
      child: child,
    );
  }
}

/// A list that goes on past the edge of its panel fades there, so nobody has
/// to guess that there is more: at the foot while rows follow, at the head
/// once some are above.
class _MoreBelow extends StatefulWidget {
  const _MoreBelow({required this.child});

  final Widget child;

  @override
  State<_MoreBelow> createState() => _MoreBelowState();
}

class _MoreBelowState extends State<_MoreBelow> {
  static const _fade = 44.0;

  double _above = 0;
  double _below = 0;

  bool _see(ScrollMetrics m) {
    if (m.axis != Axis.vertical) return false;
    // It fades in with the way to go, so the edge never jumps.
    final above = m.extentBefore.clamp(0.0, _fade);
    final below = m.extentAfter.clamp(0.0, _fade);
    if ((above - _above).abs() < .5 && (below - _below).abs() < .5) {
      return false;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _above = above;
        _below = below;
      });
    });
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _see(n.metrics),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) => _see(n.metrics),
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) {
              final h = r.height <= 0 ? 1.0 : r.height;
              final up = (_fade / h).clamp(0.0, .5);
              const full = Color(0xFFFFFFFF);
              return LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  full.withValues(alpha: 1 - _above / _fade),
                  full,
                  full,
                  full.withValues(alpha: 1 - _below / _fade),
                ],
                stops: [0, up, 1 - up, 1],
              ).createShader(r);
            },
            child: widget.child,
          ),
        ),
      );
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(14),
    child: Text(
      text,
      style: TextStyle(color: PaTokens.textSecondary, fontSize: 15),
    ),
  );
}

/// Minimal D-pad-friendly file browser for subtitle files. Starts in the
/// video's folder; no platform file-picker dependency (works on Android TV).
class SubtitleFileBrowser extends StatefulWidget {
  SubtitleFileBrowser({
    super.key,
    this.startDir,
    String? top,
    required this.onPicked,
  }) : top = top ?? (Platform.isIOS ? _documents : null);

  final String? startDir;

  /// The highest folder there is to look in, or null for the whole disk. An
  /// iPhone lets the app see its own documents only, and the path to them
  /// means nothing to a person (BUG-480).
  final String? top;

  static String? get _documents {
    final home = Platform.environment['HOME'];
    return home == null ? null : '$home/Documents';
  }

  final ValueChanged<String> onPicked;

  @override
  State<SubtitleFileBrowser> createState() => _SubtitleFileBrowserState();
}

class _SubtitleFileBrowserState extends State<SubtitleFileBrowser> {
  late Directory _dir;
  List<FileSystemEntity> _entries = const [];
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _dir = Directory(
      widget.startDir ??
          widget.top ??
          Platform.environment['HOME'] ??
          Platform.environment['USERPROFILE'] ??
          (Platform.isAndroid ? '/storage/emulated/0' : '/'),
    );
    _load();
  }

  void _load() {
    try {
      final all = _dir.listSync(followLinks: false)
        ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
      _entries = [
        ...all.whereType<Directory>().where((d) => !_name(d).startsWith('.')),
        ...all.whereType<File>().where((f) => isSubtitleFileName(_name(f))),
      ];
      _failed = false;
    } catch (e) {
      _entries = const [];
      _failed = true;
    }
  }

  static String _name(FileSystemEntity e) =>
      e.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? e.path;

  /// The way from the top folder to this one; outside of it only the name.
  String _where() {
    final top = widget.top;
    if (top == null) return _dir.path;
    final under = _under(top);
    return under == null ? _name(_dir) : under.join(' / ');
  }

  /// Folders between [top] and this one, null outside of it.
  List<String>? _under(String top) {
    List<String> parts(String path) =>
        Directory(path).uri.pathSegments.where((s) => s.isNotEmpty).toList();
    // The same folder is called «/var» and «/private/var».
    List<String> real(String path) => switch (parts(path)) {
      ['private', ...final rest] => rest,
      final all => all,
    };
    final here = real(_dir.path);
    final from = real(top);
    if (here.length < from.length) return null;
    for (var i = 0; i < from.length; i++) {
      if (here[i] != from[i]) return null;
    }
    return here.sublist(from.length);
  }

  bool _canGoUp() {
    final top = widget.top;
    if (top == null) return _dir.parent.path != _dir.path;
    return _under(top)?.isNotEmpty ?? false;
  }

  void _open(Directory d) => setState(() {
    _dir = d;
    _load();
  });

  @override
  Widget build(BuildContext context) {
    final parent = _dir.parent;
    final l = PaPlayerStrings.of(context);
    final where = _where();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (where.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: Text(
              where,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: PaTokens.textSecondary, fontSize: 13),
            ),
          ),
        if (_canGoUp())
          FocusListRow(
            key: const ValueKey('sub-file-up'),
            title: TrackPanelStrings.of(context).folderUp,
            leading: const Icon(Icons.arrow_upward_rounded),
            autofocus: _entries.isEmpty,
            onPressed: () => _open(parent),
          ),
        if (_failed) _Empty(l.cannotOpenFolder),
        if (!_failed && _entries.isEmpty) _Empty(l.noSubtitleFiles),
        for (var i = 0; i < _entries.length; i++)
          FocusListRow(
            key: ValueKey(_entries[i].path),
            title: _name(_entries[i]),
            autofocus: i == 0,
            leading: Icon(
              _entries[i] is Directory
                  ? Icons.folder_rounded
                  : Icons.subtitles_rounded,
            ),
            onPressed: () {
              final e = _entries[i];
              if (e is Directory) {
                _open(e);
              } else {
                widget.onPicked(e.path);
              }
            },
          ),
      ],
    );
  }
}

/// A small heading inside a panel ("Subtitle delay", "Volume Boost").
class _Caption extends StatelessWidget {
  const _Caption(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      child: Text(
        text,
        style: TextStyle(color: PaTokens.textSecondary, fontSize: 13),
      ),
    ),
  );
}

/// "Text size   −  120 %  +": a value with two step buttons; a null step
/// is at its end (disabled).
class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.lessKey,
    required this.valueKey,
    required this.moreKey,
    required this.label,
    required this.value,
    required this.lessTooltip,
    required this.moreTooltip,
    required this.onLess,
    required this.onMore,
  });

  final Key lessKey;
  final Key valueKey;
  final Key moreKey;
  final String label;
  final String value;
  final String lessTooltip;
  final String moreTooltip;
  final VoidCallback? onLess;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 4, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: PaTokens.text, fontSize: 15),
            ),
          ),
          FocusIconButton(
            key: lessKey,
            icon: Icons.remove_rounded,
            tooltip: lessTooltip,
            size: 40,
            onPressed: onLess,
          ),
          SizedBox(
            width: 96,
            child: Text(
              value,
              key: valueKey,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: PaTokens.text, fontSize: 15),
            ),
          ),
          FocusIconButton(
            key: moreKey,
            icon: Icons.add_rounded,
            tooltip: moreTooltip,
            size: 40,
            onPressed: onMore,
          ),
        ],
      ),
    ),
  );
}

/// Audio · Subtitles · Video (UI-014). For a remote the row is one focus
/// stop, so Up from any row of the list lands on it whatever its width:
/// the open tab lights up, Left/Right open the tab next to it at once (no
/// extra press), Down goes back into the list, Right past the last tab
/// reaches the close button. A touch, a click or a screen reader opens a
/// tab directly.
class _TrackTabs extends StatefulWidget {
  const _TrackTabs({
    required this.current,
    required this.labels,
    required this.strings,
    required this.onSelect,
  });

  final OsdPanel current;
  final TrackPanelStrings strings;
  final ValueChanged<OsdPanel> onSelect;

  /// The tabs in their order.
  final Map<OsdPanel, String> labels;

  List<OsdPanel> get order => labels.keys.toList();

  @override
  State<_TrackTabs> createState() => _TrackTabsState();
}

class _TrackTabsState extends State<_TrackTabs> {
  bool _focused = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final step = k == LogicalKeyboardKey.arrowRight
        ? 1
        : k == LogicalKeyboardKey.arrowLeft
        ? -1
        : 0;
    if (step == 0) return KeyEventResult.ignored;
    final order = widget.order;
    final next = order.indexOf(widget.current) + step;
    // Past the ends the normal traversal goes on (the close button).
    if (next < 0 || next >= order.length) return KeyEventResult.ignored;
    widget.onSelect(order[next]);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    final labels = widget.labels;
    return Semantics(
      container: true,
      label: s.tracks,
      child: Focus(
        key: const ValueKey('track-tabs'),
        onKeyEvent: _onKey,
        onFocusChange: (v) => setState(() => _focused = v),
        child: LayoutBuilder(
          builder: (context, box) => _row(context, labels, box.maxWidth),
        ),
      ),
    );
  }

  static const _pad = 14.0, _gap = 4.0;
  static const _style = TextStyle(fontSize: 17, fontWeight: FontWeight.w600);

  /// All three tabs are always whole: large text gives way in this row only
  /// as far as the panel is wide, never below its ordinary size. The lens
  /// slides to the open tab.
  Widget _row(BuildContext context, Map<OsdPanel, String> labels, double room) {
    final base = DefaultTextStyle.of(context).style.merge(_style);
    final asked = MediaQuery.textScalerOf(context).scale(17) / 17;
    // As wide as the bold words, chosen or not: nothing moves with the lens.
    List<double> measure(double scale) => [
      for (final tab in widget.order)
        () {
          final p = TextPainter(
            text: TextSpan(text: labels[tab], style: base),
            textDirection: Directionality.of(context),
            textScaler: TextScaler.linear(scale),
            maxLines: 1,
          )..layout();
          final w = p.width.ceilToDouble() + 1;
          p.dispose();
          return w;
        }(),
    ];
    final free =
        room -
        widget.order.length * 2 * _pad -
        (widget.order.length - 1) * _gap;
    var scale = asked;
    var words = measure(scale);
    final wide = words.fold(0.0, (a, b) => a + b);
    if (wide > free && asked > 1) {
      scale = (asked * (free - 4) / wide).clamp(1.0, asked);
      words = measure(scale);
    }
    final at = widget.order.indexOf(widget.current);
    final starts = <double>[];
    var x = 0.0;
    for (final w in words) {
      starts.add(x);
      x += w + 2 * _pad + _gap;
    }
    final height = (17 * 1.3 * scale + 16).ceilToDouble();
    final focused = _focused && PlayerFocusLook.of(context);
    final row = SizedBox(
      width: x - _gap,
      height: height,
      child: Stack(
        children: [
          if (at >= 0)
            AnimatedPositionedDirectional(
              duration: PaMotion.of(
                context,
              ).duration(const Duration(milliseconds: 280)),
              curve: Curves.easeOutCubic,
              start: starts[at],
              width: words[at] + 2 * _pad,
              top: 0,
              bottom: 0,
              child: _TabLens(radius: height / 2, lit: focused),
            ),
          Row(
            children: [
              for (final (i, tab) in widget.order.indexed) ...[
                if (i > 0) const SizedBox(width: _gap),
                _Tab(
                  key: ValueKey('tab-${tab.name}'),
                  label: labels[tab]!,
                  width: words[i] + 2 * _pad,
                  height: height,
                  scale: scale,
                  selected: i == at,
                  focused: focused && i == at,
                  onSelect: () {
                    if (i != at) widget.onSelect(tab);
                  },
                ),
              ],
            ],
          ),
        ],
      ),
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      // Only a panel too narrow for the words at their ordinary size.
      child: x - _gap <= room
          ? row
          : FittedBox(fit: BoxFit.scaleDown, child: row),
    );
  }
}

/// The lens under the open tab: a lighter spot of the panel with the
/// spectral edge round it. It has no backdrop of its own: glass is not laid
/// on glass. [lit]: the focus of the remote is on it.
class _TabLens extends StatelessWidget {
  const _TabLens({required this.radius, required this.lit});

  final double radius;
  final bool lit;

  @override
  Widget build(BuildContext context) => PaSpectralEdge(
    radius: radius,
    light: PaEdgeLight.quiet,
    visible: !lit,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: lit
              ? [PaTokens.focusRing, PaTokens.focusRing, PaTokens.focusRing]
              : [
                  for (final a in const [.18, .09, .13])
                    PaTokens.text.withValues(alpha: a),
                ],
          stops: const [0, .62, 1],
        ),
      ),
      child: const SizedBox.expand(),
    ),
  );
}

class _Tab extends StatefulWidget {
  const _Tab({
    super.key,
    required this.label,
    required this.width,
    required this.height,
    required this.scale,
    required this.selected,
    required this.focused,
    required this.onSelect,
  });

  final String label;
  final double width;
  final double height;

  /// Size of the text, which may be less than the system asks for.
  final double scale;
  final bool selected;

  /// The tab row has the focus and this is its open tab.
  final bool focused;
  final VoidCallback onSelect;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fg = widget.focused
        ? PaTokens.focusLabel
        : widget.selected || _hovered
        ? PaTokens.text
        : PaTokens.text.withValues(alpha: .78);
    return MinTapTarget(
      child: Semantics(
        button: true,
        selected: widget.selected,
        label: widget.label,
        onTap: widget.onSelect,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onSelect,
            child: SizedBox(
              width: widget.width,
              height: widget.height,
              child: Center(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  softWrap: false,
                  textScaler: TextScaler.linear(widget.scale),
                  style: _TrackTabsState._style.copyWith(
                    color: fg,
                    fontWeight: widget.selected
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
