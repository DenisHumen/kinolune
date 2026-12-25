// SPDX-License-Identifier: MPL-2.0

// Small overlays of the player OSD (UI-013): the gesture feedback pill
// (volume, brightness, double-tap seek, zoom), the "2×" badge while the
// video is held, the Skip Intro button and the live statistics panel.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../engine/playback_stats.dart';
import '../engine/player_engine.dart';
import '../l10n/pa_player_strings.dart';
import '../ui/tokens.dart';
import 'osd_model.dart';
import 'osd_panels.dart' show formatRate;

/// What the feedback pill shows: an icon, a text and, for volume and
/// brightness, a level 0..1.
@immutable
class OsdFeedback {
  const OsdFeedback({
    required this.icon,
    required this.label,
    this.level,
    this.alignment = Alignment.center,
  });

  final IconData icon;
  final String label;
  final double? level;

  /// Where on the screen: double-tap seeks show on their side.
  final Alignment alignment;

  @override
  bool operator ==(Object other) =>
      other is OsdFeedback &&
      other.icon == icon &&
      other.label == label &&
      other.level == level &&
      other.alignment == alignment;

  @override
  int get hashCode => Object.hash(icon, label, level, alignment);
}

/// The transient pill in the middle (or on a side) of the video.
class OsdFeedbackPill extends StatelessWidget {
  const OsdFeedbackPill({super.key, required this.feedback});

  final ValueListenable<OsdFeedback?> feedback;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ValueListenableBuilder<OsdFeedback?>(
        valueListenable: feedback,
        builder: (context, f, _) {
          if (f == null) return const SizedBox.shrink();
          // Phones in portrait: a shorter level bar, the text shrinks last.
          final compact = MediaQuery.sizeOf(context).width < 600;
          return Align(
            alignment: f.alignment,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Container(
                key: const ValueKey('osd-feedback'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: PaTokens.glassStrong,
                  borderRadius: BorderRadius.circular(PaTokens.radius),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(f.icon, color: PaTokens.text, size: 26),
                    const SizedBox(width: 12),
                    if (f.level != null) ...[
                      SizedBox(
                        width: compact ? 72 : 120,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: f.level!.clamp(0.0, 1.0),
                            minHeight: 6,
                            color: PaTokens.text,
                            backgroundColor: PaTokens.track,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Flexible(
                      child: Text(
                        f.label,
                        key: const ValueKey('osd-feedback-label'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: PaTokens.text,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The "2×" badge at the top while the video is held (speed hold).
class HoldSpeedBadge extends StatelessWidget {
  const HoldSpeedBadge({super.key, required this.holding});

  final ValueListenable<bool> holding;

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    return IgnorePointer(
      child: ValueListenableBuilder<bool>(
        valueListenable: holding,
        builder: (context, on, _) => on
            ? Align(
                alignment: Alignment.topCenter,
                child: SafeArea(
                  child: Container(
                    key: const ValueKey('osd-hold-speed'),
                    margin: const EdgeInsets.only(top: 24),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: PaTokens.glassStrong,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.fast_forward_rounded,
                          color: PaTokens.text,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          l.holdSpeed,
                          style: TextStyle(
                            color: PaTokens.text,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    );
  }
}

/// Label of the skip button for [kind]; an [anime]'s intro and credits are
/// its opening and ending (BUG-084).
String skipLabel(SkipKind kind, PaPlayerStrings l, {bool anime = false}) =>
    switch (kind) {
      SkipKind.intro => anime ? l.skipOpening : l.skipIntro,
      SkipKind.recap => l.skipRecap,
      SkipKind.credits => anime ? l.skipEnding : l.skipCredits,
    };

/// "Skip Intro" / "Skip Credits" at the bottom right while the playhead is
/// in a [SkipSegment] (the segments come from PLAY-011 through
/// `PlayRequest.skipSegments`). Shown with or without the OSD.
class SkipSegmentButton extends StatelessWidget {
  const SkipSegmentButton({
    super.key,
    required this.segment,
    required this.onSkip,
    required this.compact,
    required this.osdVisible,
    this.focusNode,
    this.countdown,
  });

  final SkipSegment segment;

  /// Seconds until the player skips by itself ([SkipMode.auto]); null:
  /// it waits for the button.
  final int? countdown;
  final VoidCallback onSkip;
  final bool compact;
  final bool osdVisible;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    // Above the bottom bar while the OSD is up, low in the corner otherwise.
    final bottom = osdVisible ? (compact ? 200.0 : 150.0) : 48.0;
    return AnimatedPositioned(
      duration: MediaQuery.of(context).disableAnimations
          ? Duration.zero
          : PaTokens.osdFade,
      right: compact ? 16 : 48,
      bottom: bottom,
      child: SafeArea(
        child: FilledButton.icon(
          key: const ValueKey('osd-skip-segment'),
          focusNode: focusNode,
          style: FilledButton.styleFrom(
            backgroundColor: PaTokens.text,
            foregroundColor: PaTokens.bg,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          onPressed: onSkip,
          icon: const Icon(Icons.skip_next_rounded),
          label: Text(
            countdown == null
                ? skipLabel(segment.kind, l, anime: segment.anime)
                : '${skipLabel(segment.kind, l, anime: segment.anime)} '
                      '($countdown)',
          ),
        ),
      ),
    );
  }
}

/// Live statistics ("stats for nerds") at the top left: the stats model
/// the engine fills while shown (PLAY-010: input, decoder, output, frames,
/// audio path, buffer against the network) and its extra rows; engines
/// without the model show their technical summary. Does not take focus or
/// input: it is switched by S, or by «Показывать статистику» in the info
/// panel (remote: Info, or the OSD info button).
class StatsOverlay extends StatelessWidget {
  const StatsOverlay({super.key, required this.engine, required this.zoom});

  final PlayerEngine engine;
  final ValueListenable<VideoZoom> zoom;

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 600;
    // Phones in landscape are short: smaller rows, and what does not fit is
    // cut off at the bottom rather than overflowing.
    final short = size.height < 500;
    // Low and wide (a phone in landscape, a TV): two columns, so the rows
    // end above the OSD controls.
    final twoColumns = size.height < 620 && size.width >= 600;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.topLeft,
        child: SafeArea(
          child: Container(
            key: const ValueKey('osd-stats'),
            margin: EdgeInsets.fromLTRB(
              compact ? 12 : 32,
              short ? 64 : 84,
              12,
              12,
            ),
            padding: EdgeInsets.all(short ? 8 : 12),
            constraints: BoxConstraints(
              maxWidth: twoColumns ? 640 : (compact ? 280 : 360),
            ),
            clipBehavior: Clip.hardEdge,
            decoration: BoxDecoration(
              // Matte: a blur over the film would count in what is measured.
              color: PaTokens.sunken.withValues(alpha: .84),
              borderRadius: BorderRadius.circular(PaTokens.radius),
            ),
            child: ValueListenableBuilder<EngineState>(
              valueListenable: engine.state,
              builder: (context, s, _) {
                final model = s.playbackStats;
                final file = s.info['File'];
                final rows = <(String, String)>[
                  if (model == null)
                    for (final e in s.info.entries)
                      (l.engineInfoKey(e.key), e.value)
                  else ...[
                    if (file != null) (l.engineInfoKey('File'), file),
                    for (final (k, v) in model.rows(l.engineInfoKey))
                      (l.engineInfoKey(k), v),
                  ],
                  for (final e in s.stats.entries)
                    (l.engineInfoKey(e.key), e.value),
                  (l.speed, formatRate(s.rate)),
                  (l.zoom, OsdSidePanelLabels.zoom(zoom.value, l)),
                  (l.volume, '${s.volume.round()} %'),
                  (l.infoPosition, formatDuration(s.position)),
                ];
                // QA-007: the indicator «сеть против битрейта» is coloured
                // like a traffic light.
                final versus = l.engineInfoKey(networkVersusBitrateRow);
                final fit = model?.networkFit;
                final size = short ? 10.5 : 12.0;
                final words = TextStyle(
                  color: PaTokens.text,
                  fontSize: size,
                  fontFeatures: const [FontFeature.tabularFigures()],
                );
                // The values stand in a column of their own, after the
                // longest name.
                double names(List<(String, String)> rows) {
                  final p = TextPainter(
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                    maxLines: 1,
                  );
                  var w = 0.0;
                  for (final (k, _) in rows) {
                    p
                      ..text = TextSpan(
                        text: k,
                        style: DefaultTextStyle.of(context).style.merge(words),
                      )
                      ..layout();
                    w = math.max(w, p.width);
                  }
                  p.dispose();
                  return w.ceilToDouble() + 1;
                }

                Widget row(String k, String v, double names) => Padding(
                  key: fit != null && k == versus
                      ? const ValueKey('osd-stats-network-fit')
                      : null,
                  padding: EdgeInsets.symmetric(vertical: twoColumns ? .5 : 1),
                  child: LayoutBuilder(
                    builder: (context, box) => Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: math.min(names, box.maxWidth * .5),
                          child: Text(
                            k,
                            style: words.copyWith(
                              color: PaTokens.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            v,
                            style: fit != null && k == versus
                                ? words.copyWith(
                                    color: networkFitColor(fit),
                                    fontWeight: FontWeight.w600,
                                  )
                                : words,
                          ),
                        ),
                      ],
                    ),
                  ),
                );

                Widget column(List<(String, String)> rows) {
                  final w = names(rows);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [for (final (k, v) in rows) row(k, v, w)],
                  );
                }

                return SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.statistics,
                        style: TextStyle(
                          color: PaTokens.text,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (model?.transcodeAdvised ?? false)
                        Padding(
                          key: const ValueKey('osd-stats-transcode'),
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            l.transcodeHint,
                            style: TextStyle(
                              color: const Color(0xFFFFC857),
                              fontSize: short ? 10.5 : 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      if (twoColumns)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: column(
                                rows.sublist(0, (rows.length + 1) ~/ 2),
                              ),
                            ),
                            const SizedBox(width: 24),
                            Expanded(
                              child: column(
                                rows.sublist((rows.length + 1) ~/ 2),
                              ),
                            ),
                          ],
                        )
                      else
                        column(rows),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Colour of the indicator «сеть против битрейта» (QA-007): green when
/// the network has room, yellow when it is tight, red when it is slower
/// than the stream.
Color networkFitColor(NetworkFit fit) => switch (fit) {
  NetworkFit.enough => const Color(0xFF45CF78),
  NetworkFit.tight => const Color(0xFFFFC857),
  NetworkFit.short => const Color(0xFFFF5C64),
};

/// Labels shared by the panels and overlays.
abstract final class OsdSidePanelLabels {
  static String zoom(VideoZoom z, PaPlayerStrings l) => switch (z) {
    VideoZoom.fit => l.zoomFit,
    VideoZoom.fill => l.zoomFill,
    VideoZoom.stretch => l.zoomStretch,
    VideoZoom.ratio16x9 => '16:9', // l10n-ignore
    VideoZoom.ratio4x3 => '4:3', // l10n-ignore
    VideoZoom.ratio235 => '2.35:1', // l10n-ignore
  };
}
