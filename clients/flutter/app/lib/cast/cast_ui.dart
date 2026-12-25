// SPDX-License-Identifier: MPL-2.0
//
// PLAY-012 (ADR-0153): the cast button (player OSD, detail pages), the
// device list, the «this device can't play it» dialog and the
// mini-controller docked in the shell while casting.

import 'package:material_ui/material_ui.dart';

import '../integration/player.dart'
    show PlayerBarLayout, PlayerGlyph, Scrubber, sideButton, transportButton;
import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'cast_controller.dart';
import 'cast_plan.dart';
import 'cast_platform.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../widgets/device_art.dart';
import '../widgets/elsewhere_bar.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/thing_row.dart';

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
Rect? anchorOf(BuildContext context) => globalBoxOf(context);

/// Asks where to cast: the devices found, or «Stop casting» when a session
/// runs. Null when the user closed the list; [stopKey] for stopping.
Future<CastDevice?> pickCastDevice(
  BuildContext context,
  CastController controller,
) {
  final l = context.l10n;
  return showKForm<CastDevice>(
    context: context,
    maxWidth: 440,
    builder: (context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final session = controller.session;
        return FormWindow(
          key: const ValueKey('cast-picker'),
          title: l.castPickerTitle,
          padded: false,
          other: session == null
              ? null
              : KButton(
                  key: stopKey,
                  icon: Icons.stop_rounded,
                  label: l.castStop,
                  onPressed: () {
                    Navigator.pop(context);
                    controller.stop();
                  },
                ),
          children: [
            for (final (i, d) in controller.devices.indexed)
              ThingRow(
                key: ValueKey('cast-device-${d.id}'),
                autofocus: i == 0,
                picture: SizedBox(
                  width: 58,
                  child: Center(
                    child: DeviceArt(
                      kind: SyncDeviceKind.tv,
                      height: 36,
                      lit: session?.device == d,
                      busy: controller.connecting == d,
                    ),
                  ),
                ),
                title: castDeviceName(l, d),
                selected: session?.device == d,
                trailing: RowTick(on: session?.device == d),
                onTap: () => Navigator.pop(context, d),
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
    builder: (context) => KWindow(
      key: const ValueKey('cast-unsupported'),
      title: l.castUnsupportedTitle(castDeviceName(l, device)),
      message: '${castProblemText(l, u)}\n\n${l.castUnsupportedHint}',
      actions: [
        KButton(
          autofocus: KDensity.of(context).isTv,
          label: l.castCancel,
          onPressed: () => Navigator.pop(context, false),
        ),
        KButton(
          key: const ValueKey('cast-try-anyway'),
          label: l.castTryAnyway,
          onPressed: () => Navigator.pop(context, true),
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

/// How much of the title was watched; null: its length is not known.
double? _watched(CastSession s) {
  final all = s.duration.inMilliseconds;
  return all <= 0 ? null : (s.position.inMilliseconds / all).clamp(0.0, 1.0);
}

IconData _castIcon(CastSession s) => s.device.tech == CastTech.airPlay
    ? Icons.airplay_rounded
    : Icons.cast_connected_rounded;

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
      progress: _watched(s),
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
  static const double radius = ElsewhereBar.radius;

  @override
  Widget build(BuildContext context) {
    final c = controller ?? CastController.instance;
    if (!c.offered) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final s = c.session;
        if (s == null) return const SizedBox.shrink();
        return LayoutBuilder(
          key: const ValueKey('cast-mini-bar'),
          builder: (context, box) {
            final wide = box.maxWidth >= 640;
            return ElsewhereBar(
              title: s.request.title,
              where: context.l10n.castOnDevice(
                castDeviceName(context.l10n, s.device),
              ),
              whereIcon: _castIcon(s),
              artUrl: s.request.artworkUrl,
              artSeed: s.request.itemId,
              onOpen: wide ? null : () => showCastControls(context, c),
              actions: [
                ..._castTransport(context, c, s, skips: wide),
                if (wide) const SizedBox(width: 16),
                _castStop(context, c),
              ],
              below: wide
                  ? Scrubber(
                      key: const ValueKey('cast-mini-seek'),
                      inline: true,
                      position: _positionOf(s),
                      duration: s.duration,
                      onSeek: c.seek,
                    )
                  : null,
            );
          },
        );
      },
    );
  }
}

/// All the controls of the cast session on a phone: what plays on the TV,
/// the timeline, ±10 s, play, stop.
Future<void> showCastControls(BuildContext context, CastController c) {
  return showKSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final s = c.session;
        if (s == null) return const SizedBox(height: 120);
        final l = context.l10n;
        final theme = Theme.of(context).textTheme;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            key: const ValueKey('cast-controls'),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DeviceArt(
                  kind: SyncDeviceKind.tv,
                  height: 128,
                  artUrl: s.request.artworkUrl,
                  artSeed: s.request.artworkUrl == null
                      ? null
                      : s.request.itemId,
                ),
                const SizedBox(height: 14),
                Text(
                  s.request.title,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: theme.titleLarge,
                ),
                const SizedBox(height: 2),
                Text(
                  l.castOnDevice(castDeviceName(l, s.device)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.bodyMedium?.copyWith(
                    color: KColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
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
                  spacing: 22,
                  children: _castTransport(context, c, s, sheet: true),
                ),
                const SizedBox(height: 16),
                KButton(
                  key: const ValueKey('cast-sheet-stop'),
                  icon: Icons.stop_rounded,
                  label: l.castStop,
                  onPressed: () {
                    Navigator.pop(context);
                    c.stop();
                  },
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
