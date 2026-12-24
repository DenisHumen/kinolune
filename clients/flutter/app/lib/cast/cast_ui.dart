// SPDX-License-Identifier: MPL-2.0
//
// PLAY-012 (ADR-0153): the cast button (player OSD, detail pages), the
// device list, the «this device can't play it» dialog and the
// mini-controller docked in the shell while casting.

import 'package:material_ui/material_ui.dart';

import '../integration/player.dart'
    show
        PlayerBarLayout,
        PlayerBarSurface,
        PlayerGlyph,
        Scrubber,
        sideButton,
        transportButton;
import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/dialog_option.dart';
import 'cast_controller.dart';
import 'cast_plan.dart';
import 'cast_platform.dart';
import '../widgets/artwork.dart';
import '../widgets/k_overlays.dart';

/// Runs discovery while [child] is on screen and rebuilds it with the
/// controller.
class CastWatch extends StatefulWidget {
  const CastWatch({super.key, required this.builder, this.controller});

  final Widget Function(BuildContext context, CastController controller)
  builder;
  final CastController? controller;

  @override
  State<CastWatch> createState() => _CastWatchState();
}

class _CastWatchState extends State<CastWatch> {
  late final CastController _c = widget.controller ?? CastController.instance;

  @override
  void initState() {
    super.initState();
    _c.watch();
  }

  @override
  void dispose() {
    _c.unwatch();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _c,
    builder: (context, _) => widget.builder(context, _c),
  );
}

/// The name of [device] for the user: the device's own, «AirPlay» for the
/// system picker's entry.
String castDeviceName(AppLocalizations l, CastDevice device) =>
    device.name.isEmpty && device.tech == CastTech.airPlay
    ? l.castAirPlay
    : device.name;

/// Global rectangle of [context]'s render box (the AirPlay picker opens
/// there).
Rect? anchorOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Asks where to cast: the devices found, or «Stop casting» when a session
/// runs. Null when the user closed the list; [stopKey] for stopping.
Future<CastDevice?> pickCastDevice(
  BuildContext context,
  CastController controller,
) {
  final l = context.l10n;
  return showKDialog<CastDevice>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final session = controller.session;
        return SimpleDialog(
          key: const ValueKey('cast-picker'),
          title: Text(
            l.castPickerTitle,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          children: [
            for (final d in controller.devices)
              DialogOption(
                key: ValueKey('cast-device-${d.id}'),
                onPressed: () => Navigator.pop(context, d),
                child: Row(
                  children: [
                    Icon(
                      d.tech == CastTech.airPlay
                          ? Icons.airplay_rounded
                          : Icons.cast_rounded,
                      color: session?.device == d
                          ? KColors.accent
                          : KColors.textSecondary,
                    ),
                    const SizedBox(width: 16),
                    Expanded(child: Text(castDeviceName(l, d))),
                  ],
                ),
              ),
            if (session != null)
              DialogOption(
                key: stopKey,
                onPressed: () {
                  Navigator.pop(context);
                  controller.stop();
                },
                child: Text(l.castStop),
              ),
          ],
        );
      },
    ),
  );
}

/// Key of «Stop casting» in the device list.
const stopKey = ValueKey('cast-stop');

/// The cast icon: hidden until a device is found. [onPick] casts to the
/// chosen device; [anchor] is this button's rectangle.
class CastButton extends StatelessWidget {
  const CastButton({
    super.key,
    required this.onPick,
    this.color = KColors.onArt,
    this.controller,
  });

  final Future<void> Function(CastDevice device, Rect? anchor) onPick;
  final Color color;
  final CastController? controller;

  @override
  Widget build(BuildContext context) {
    return CastWatch(
      controller: controller,
      builder: (context, c) {
        if (!c.hasDevices) return const SizedBox.shrink();
        final casting = c.session != null || c.connecting != null;
        return IconButton(
          key: const ValueKey('cast-button'),
          color: casting ? KColors.accent : color,
          tooltip: context.l10n.castButtonTooltip,
          icon: Icon(
            c.devices.every((d) => d.tech == CastTech.airPlay)
                ? Icons.airplay_rounded
                : (casting ? Icons.cast_connected_rounded : Icons.cast_rounded),
          ),
          onPressed: () => _press(context, c),
        );
      },
    );
  }

  Future<void> _press(BuildContext context, CastController c) async {
    final anchor = anchorOf(context);
    // AirPlay alone: the system picker is the device list.
    final device = c.session == null && c.devices.length == 1
        ? c.devices.single
        : await pickCastDevice(context, c);
    if (device == null) return;
    await onPick(device, anchor);
  }
}

/// The reason [problem] for the «can't play» dialog.
String castProblemText(AppLocalizations l, CastUnsupported u) {
  final what = u.detail ?? '';
  return switch (u.problem) {
    CastProblem.container => l.castProblemContainer(what),
    CastProblem.videoCodec => l.castProblemVideo(what),
    CastProblem.audioCodec => l.castProblemAudio(what),
    CastProblem.picture => l.castProblemPicture(what),
    CastProblem.hdr => l.castProblemHdr,
    CastProblem.parts => l.castProblemParts,
    CastProblem.unknown => l.castProblemUnknown,
  };
}

/// «[device] can't play this file»: why, and how to watch it anyway. True
/// when the user wants to try anyway.
Future<bool> showCastUnsupported(
  BuildContext context,
  CastDevice device,
  CastUnsupported u,
) async {
  final l = context.l10n;
  final tryIt = await showKDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('cast-unsupported'),
      title: Text(l.castUnsupportedTitle(castDeviceName(l, device))),
      content: Text('${castProblemText(l, u)}\n\n${l.castUnsupportedHint}'),
      actions: [
        TextButton(
          key: const ValueKey('cast-try-anyway'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.castTryAnyway),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l.castCancel),
        ),
      ],
    ),
  );
  return tryIt ?? false;
}

/// Step of the cast bar's skip buttons.
const _step = Duration(seconds: 10);

Duration _positionOf(CastSession s) =>
    s.position > s.duration && s.duration > Duration.zero
    ? s.duration
    : s.position;

/// What plays and where, with the artwork when there is one.
class _CastTitle extends StatelessWidget {
  const _CastTitle({required this.session, this.artwork = 48});

  final CastSession session;

  /// Height of the picture.
  final double artwork;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(artwork * .2),
          child: SizedBox.square(
            dimension: artwork,
            child: session.request.artworkUrl == null
                ? ColoredBox(
                    color: KColors.overlay(.08),
                    child: Icon(
                      Icons.movie_outlined,
                      size: artwork * .5,
                      color: KColors.textSecondary,
                    ),
                  )
                : Artwork(
                    url: session.request.artworkUrl,
                    seed: session.request.itemId,
                    style: ArtStyle.backdrop,
                  ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                session.request.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.titleSmall,
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Icon(
                    session.device.tech == CastTech.airPlay
                        ? Icons.airplay_rounded
                        : Icons.cast_connected_rounded,
                    size: 14,
                    color: KColors.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      l.castOnDevice(castDeviceName(l, session.device)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.labelSmall?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Back, play, forward in the signs of the player bar.
List<Widget> _castTransport(
  BuildContext context,
  CastController c,
  CastSession s, {
  bool skips = true,
  bool sheet = false,
}) {
  final l = context.l10n;
  const layout = PlayerBarLayout.touch;
  final pos = _positionOf(s);
  return [
    if (skips)
      transportButton(
        layout,
        PlayerGlyph.back,
        key: sheet
            ? const ValueKey('cast-sheet-back')
            : const ValueKey('cast-mini-back'),
        label: '${_step.inSeconds}',
        tooltip: l.castBack(_step.inSeconds),
        onPressed: () => c.seek(pos > _step ? pos - _step : Duration.zero),
      ),
    transportButton(
      layout,
      s.playing ? PlayerGlyph.pause : PlayerGlyph.play,
      key: sheet
          ? const ValueKey('cast-sheet-play')
          : const ValueKey('cast-mini-play'),
      tooltip: s.playing ? l.castPause : l.castPlay,
      onPressed: c.togglePause,
    ),
    if (skips)
      transportButton(
        layout,
        PlayerGlyph.forward,
        key: sheet
            ? const ValueKey('cast-sheet-forward')
            : const ValueKey('cast-mini-forward'),
        label: '${_step.inSeconds}',
        tooltip: l.castForward(_step.inSeconds),
        onPressed: () => c.seek(pos + _step),
      ),
  ];
}

Widget _castStop(BuildContext context, CastController c) => sideButton(
  PlayerBarLayout.touch,
  key: const ValueKey('cast-mini-stop'),
  icon: Icons.stop_rounded,
  tooltip: context.l10n.castStop,
  onPressed: c.stop,
);

/// The bar while casting, in the look of the player's (DSN-047). A wide
/// window has every control on it; a phone shows the title, play and stop,
/// and a tap opens the rest.
class CastMiniBar extends StatelessWidget {
  const CastMiniBar({super.key, this.controller});

  final CastController? controller;

  /// Corners of the bar (the shell draws its shadow).
  static const double radius = 24;

  @override
  Widget build(BuildContext context) {
    final c = controller ?? CastController.instance;
    if (!c.offered) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final s = c.session;
        if (s == null) return const SizedBox.shrink();
        return Material(
          type: MaterialType.transparency,
          child: Stack(
            key: const ValueKey('cast-mini-bar'),
            children: [
              const Positioned.fill(child: PlayerBarSurface(radius: radius)),
              LayoutBuilder(
                builder: (context, box) => box.maxWidth >= 640
                    ? _wide(context, c, s)
                    : _narrow(context, c, s),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _wide(BuildContext context, CastController c, CastSession s) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(child: _CastTitle(session: s)),
                ..._castTransport(context, c, s),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: _castStop(context, c),
                  ),
                ),
              ],
            ),
            Scrubber(
              key: const ValueKey('cast-mini-seek'),
              inline: true,
              position: _positionOf(s),
              duration: s.duration,
              onSeek: c.seek,
            ),
          ],
        ),
      );

  Widget _narrow(BuildContext context, CastController c, CastSession s) {
    final dur = s.duration.inMilliseconds;
    return InkWell(
      borderRadius: BorderRadius.circular(radius),
      onTap: () => showCastControls(context, c),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(child: _CastTitle(session: s, artwork: 40)),
                ..._castTransport(context, c, s, skips: false),
                _castStop(context, c),
              ],
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: dur <= 0
                      ? 0
                      : (s.position.inMilliseconds / dur).clamp(0.0, 1.0),
                  minHeight: 3,
                  backgroundColor: KColors.overlay(.16),
                  color: KColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// All the controls of the cast session on a phone: the timeline, ±10 s,
/// play, stop.
Future<void> showCastControls(BuildContext context, CastController c) {
  return showKSheet<void>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final s = c.session;
        if (s == null) return const SizedBox(height: 120);
        final l = context.l10n;
        return SafeArea(
          child: Padding(
            key: const ValueKey('cast-controls'),
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _CastTitle(session: s, artwork: 64),
                const SizedBox(height: 16),
                Scrubber(
                  key: const ValueKey('cast-seek'),
                  inline: true,
                  position: _positionOf(s),
                  duration: s.duration,
                  onSeek: c.seek,
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: 20,
                  children: _castTransport(context, c, s, sheet: true),
                ),
                const SizedBox(height: 8),
                TextButton(
                  key: const ValueKey('cast-sheet-stop'),
                  style: TextButton.styleFrom(
                    foregroundColor: KColors.textPrimary,
                  ),
                  onPressed: () {
                    Navigator.pop(context);
                    c.stop();
                  },
                  child: Text(l.castStop),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
