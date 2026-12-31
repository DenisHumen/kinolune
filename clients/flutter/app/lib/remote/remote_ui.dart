// SPDX-License-Identifier: MPL-2.0
//
// The phone as a remote (UI-050): the strip above the tabs while another
// device of this profile plays a title, and the full remote: the picture of
// the film as the lamp of the page, timeline, play and skips, the wheel
// (remote_wheel.dart), Back, volume and Home.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../integration/player.dart'
    show
        FocusIconButton,
        PlayerBarLayout,
        PlayerGlyph,
        Scrubber,
        sideButton,
        transportButton;
import '../l10n/l10n.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../theme/kinolune_theme.dart';
import '../widgets/art_room.dart';
import '../widgets/artwork.dart';
import '../widgets/back_icon.dart';
import '../widgets/device_art.dart';
import '../widgets/elsewhere_bar.dart';
import '../widgets/focusable.dart';
import '../widgets/hero_scrim.dart' show textOnHero;
import '../widgets/k_overlays.dart' show globalBoxOf;
import '../widgets/long_press_menu.dart';
import 'remote_controller.dart';
import 'remote_protocol.dart';
import 'remote_wheel.dart';

/// What the skip buttons of the remote do.
const remoteSkip = Duration(seconds: 10);

String _device(AppLocalizations l, RemotePlayer p) =>
    p.deviceName ?? l.devicesHandoffAnotherDevice;

/// Opens the remote of [deviceId] over everything.
Future<void> openRemote(
  BuildContext context,
  RemoteController remote,
  String deviceId,
) async {
  // BUG-262: the island is tapped while the remote is on the screen.
  if (_RemoteScreenState._open?._show(remote, deviceId) ?? false) return;
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => RemoteScreen(remote: remote, deviceId: deviceId),
    ),
  );
}

/// Rebuilds [builder] every second while [playing]: the position runs on
/// between two reports.
class _Ticking extends StatefulWidget {
  const _Ticking({required this.playing, required this.builder});

  final bool playing;
  final WidgetBuilder builder;

  @override
  State<_Ticking> createState() => _TickingState();
}

class _TickingState extends State<_Ticking> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(_Ticking old) {
    super.didUpdateWidget(old);
    _follow();
  }

  void _follow() {
    if (!widget.playing) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// «Играет на ТВ» above the tabs: the title, play or pause; a tap opens the
/// remote, a swipe puts the strip away until something else plays.
class RemoteMiniBar extends StatelessWidget {
  const RemoteMiniBar({super.key, required this.remote, required this.player});

  final RemoteController remote;
  final RemotePlayer player;

  static const double radius = ElsewhereBar.radius;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final s = player.state;
    return Dismissible(
      key: ValueKey('remote-mini-${player.deviceId}'),
      onDismissed: (_) => remote.hide(player),
      child: ElsewhereBar(
        title: s.title,
        where: l.castOnDevice(_device(l, player)),
        whereIcon: Icons.tv_rounded,
        artUrl: s.posterUrl,
        artSeed: s.title,
        openKey: const ValueKey('remote-mini-open'),
        onOpen: () => openRemote(context, remote, player.deviceId),
        actions: [
          _Ticking(
            playing: s.playing,
            builder: (_) => transportButton(
              PlayerBarLayout.touch,
              s.playing ? PlayerGlyph.pause : PlayerGlyph.play,
              key: const ValueKey('remote-mini-play'),
              tooltip: s.playing ? l.castPause : l.castPlay,
              progress: _watched(player, remote.now),
              onPressed: () => remote.send(
                player.deviceId,
                RemoteCommand(
                  s.playing ? RemoteButton.pause : RemoteButton.play,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// How much of the title was watched there; null: its length is not known.
double? _watched(RemotePlayer p, DateTime now) => p.state.durationMs <= 0
    ? null
    : (p.positionAt(now) / p.state.durationMs).clamp(0.0, 1.0);

/// The remote of one device. Closes itself when nothing plays there.
class RemoteScreen extends StatefulWidget {
  const RemoteScreen({super.key, required this.remote, required this.deviceId});

  final RemoteController remote;
  final String deviceId;

  @override
  State<RemoteScreen> createState() => _RemoteScreenState();
}

class _RemoteScreenState extends State<RemoteScreen> {
  late String _deviceId = widget.deviceId;
  late RemotePlayer? _last = widget.remote[_deviceId];
  bool _closing = false;

  static _RemoteScreenState? _open;

  /// Shows [deviceId] here; false when this screen is not the one in front.
  bool _show(RemoteController remote, String deviceId) {
    final player = remote[deviceId];
    if (player == null || _closing || !identical(remote, _c)) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    setState(() {
      _deviceId = deviceId;
      _last = player;
    });
    return true;
  }

  RemoteController get _c => widget.remote;

  @override
  void initState() {
    super.initState();
    _open = this;
    _c.addListener(_onChange);
  }

  @override
  void dispose() {
    if (identical(_open, this)) _open = null;
    _c.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    final p = _c[_deviceId];
    if (p != null) {
      setState(() => _last = p);
      return;
    }
    if (_closing) return;
    _closing = true;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _send(
    RemoteButton button, {
    int ms = 0,
    bool held = false,
  }) async {
    final ok = await _c.send(
      _deviceId,
      RemoteCommand(button, ms: ms, held: held),
    );
    if (ok || !mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.l10n.remoteUnreachable)));
  }

  Future<void> _tap(RemoteButton button, {int ms = 0}) {
    unawaited(HapticFeedback.selectionClick());
    return _send(button, ms: ms);
  }

  /// Another device that plays now.
  Future<void> _choose(BuildContext at) async {
    final l = context.l10n;
    final id = await showLongPressMenu<String>(
      context,
      label: l.remoteChooseDevice,
      anchor: globalBoxOf(at),
      sections: [
        [
          for (final o in _c.players)
            LongPressMenuAction(
              value: o.deviceId,
              key: ValueKey('remote-device-${o.deviceId}'),
              icon: Icons.check_rounded,
              label: _device(l, o),
              selected: o.deviceId == _deviceId,
            ),
        ],
      ],
    );
    if (id == null || !mounted) return;
    setState(() {
      _deviceId = id;
      _last = _c[id] ?? _last;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = _last;
    if (p == null) return const Scaffold();
    final art = p.state.posterUrl;
    return ArtRoomSource(
      backdropUrl: null,
      posterUrl: art,
      seed: p.state.title,
      child: Scaffold(
        key: const ValueKey('remote-screen'),
        body: LayoutBuilder(
          builder: (context, box) => box.maxWidth > box.maxHeight
              ? _wide(context, p, box)
              : _tall(context, p, box),
        ),
      ),
    );
  }

  /// Everything under the picture: words, line of time, transport, wheel
  /// and keys, with the air between them. The rest of the height is the
  /// picture's and the wheel's.
  static const _besides = 338.0;

  Widget _tall(BuildContext context, RemotePlayer p, BoxConstraints box) {
    final safe = MediaQuery.paddingOf(context);
    final large = MediaQuery.textScalerOf(context).scale(10) / 10;
    final free =
        box.maxHeight - safe.vertical - _besides - 40 * (large - 1).clamp(0, 2);
    final wheel = p.state.pad ? (free * .62).clamp(180.0, 256.0) : 0.0;
    final picture = math.max(0.0, free - wheel) + safe.top + 56;
    return Stack(
      children: [
        // As far as the words stand on it.
        _Picture(state: p.state, height: picture + 84),
        SafeArea(
          child: Column(
            children: [
              _header(context, p),
              Expanded(
                child: _Middle(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        SizedBox(height: math.max(0, picture - safe.top - 56)),
                        _words(context, p),
                        const SizedBox(height: 4),
                        ..._transport(context, p),
                        const SizedBox(height: 18),
                        if (p.state.pad) ...[
                          RemoteWheel(
                            size: wheel,
                            onPress: _send,
                            onHeld: (b) => _send(b, held: true),
                          ),
                          const SizedBox(height: 18),
                        ],
                        _keys(context, p),
                        const SizedBox(height: 14),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _wide(BuildContext context, RemotePlayer p, BoxConstraints box) {
    final safe = MediaQuery.paddingOf(context);
    final free = box.maxHeight - safe.vertical - 56 - 12 - 60 - 16;
    final wheel = free.clamp(168.0, 300.0);
    return Stack(
      children: [
        _Picture(state: p.state, height: box.maxHeight, half: true),
        SafeArea(
          child: Column(
            children: [
              _header(context, p),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      flex: 11,
                      child: _Middle(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(28, 0, 20, 16),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              _words(context, p),
                              const SizedBox(height: 4),
                              ..._transport(context, p),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 9,
                      child: _Middle(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (p.state.pad) ...[
                              RemoteWheel(
                                size: wheel,
                                onPress: _send,
                                onHeld: (b) => _send(b, held: true),
                              ),
                              const SizedBox(height: 14),
                            ],
                            _keys(context, p),
                            const SizedBox(height: 12),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _header(BuildContext context, RemotePlayer p) {
    final l = context.l10n;
    final others = _c.players.any((o) => o.deviceId != _deviceId);
    final name = Builder(
      builder: (at) => KFocusable(
        key: const ValueKey('remote-devices'),
        onActivate: others ? () => unawaited(_choose(at)) : null,
        focusable: others,
        radius: 999,
        focusScale: 1,
        light: false,
        shadow: false,
        semanticLabel: _device(l, p),
        builder: (context, active) => Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: KColors.lens.withValues(alpha: active && others ? .8 : .56),
          ),
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                DeviceArt(
                  kind: SyncDeviceKind.tv,
                  height: 22,
                  lit: p.state.playing,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    _device(l, p),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (others) ...[
                  const SizedBox(width: 4),
                  const Icon(Icons.expand_more_rounded, size: 20),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return GestureDetector(
      // Down, as the page came: the finger puts it away.
      onVerticalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) > 300) Navigator.of(context).maybePop();
      },
      behavior: HitTestBehavior.translucent,
      child: SizedBox(
        height: 56,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 44,
                child: PaGlass(
                  borderRadius: BorderRadius.circular(22),
                  child: sideButton(
                    PlayerBarLayout.touch,
                    key: const ValueKey('remote-close'),
                    icon: Icons.keyboard_arrow_down_rounded,
                    tooltip: l.remoteClose,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: Center(child: name)),
              // The name stands in the middle of the page.
              const SizedBox(width: 52),
            ],
          ),
        ),
      ),
    );
  }

  Widget _words(BuildContext context, RemotePlayer p) {
    final s = p.state;
    final theme = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          s.title,
          key: const ValueKey('remote-title'),
          maxLines: 2,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: theme.headlineMedium,
        ),
        if (s.subtitle case final line?) ...[
          const SizedBox(height: 4),
          Text(
            line,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.bodyMedium?.copyWith(color: textOnHero),
          ),
        ],
      ],
    );
  }

  List<Widget> _transport(BuildContext context, RemotePlayer p) {
    final l = context.l10n;
    final s = p.state;
    return [
      _Ticking(
        playing: s.playing,
        builder: (_) => Scrubber(
          key: const ValueKey('remote-seek'),
          inline: true,
          position: Duration(milliseconds: p.positionAt(_c.now)),
          duration: Duration(milliseconds: s.durationMs),
          onSeek: (to) => _tap(RemoteButton.seek, ms: to.inMilliseconds),
        ),
      ),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 22,
        children: [
          transportButton(
            PlayerBarLayout.touch,
            PlayerGlyph.back,
            key: const ValueKey('remote-skip-back'),
            label: '${remoteSkip.inSeconds}',
            tooltip: l.castBack(remoteSkip.inSeconds),
            onPressed: () =>
                _tap(RemoteButton.skip, ms: -remoteSkip.inMilliseconds),
          ),
          _play(context, p),
          transportButton(
            PlayerBarLayout.touch,
            PlayerGlyph.forward,
            key: const ValueKey('remote-skip-forward'),
            label: '${remoteSkip.inSeconds}',
            tooltip: l.castForward(remoteSkip.inSeconds),
            onPressed: () =>
                _tap(RemoteButton.skip, ms: remoteSkip.inMilliseconds),
          ),
        ],
      ),
    ];
  }

  /// One ring on the page: on the wheel when it is there, otherwise here.
  Widget _play(BuildContext context, RemotePlayer p) {
    final l = context.l10n;
    final s = p.state;
    final glyph = s.playing ? PlayerGlyph.pause : PlayerGlyph.play;
    void press() => _tap(s.playing ? RemoteButton.pause : RemoteButton.play);
    if (!s.pad) {
      return transportButton(
        PlayerBarLayout.touch,
        glyph,
        key: const ValueKey('remote-play'),
        tooltip: s.playing ? l.castPause : l.castPlay,
        progress: _watched(p, _c.now),
        onPressed: press,
      );
    }
    return FocusIconButton(
      key: const ValueKey('remote-play'),
      glyph: glyph,
      tooltip: s.playing ? l.castPause : l.castPlay,
      onPressed: press,
      size: 56,
      iconSize: 34,
    );
  }

  /// Back, the volume, Home: three drops of one glass.
  Widget _keys(BuildContext context, RemotePlayer p) {
    final l = context.l10n;
    final home = p.state.pad;
    const h = 58.0;
    return LayoutBuilder(
      builder: (context, box) {
        // A narrow phone gives the volume and the gaps less room.
        final sides = home ? 2 : 1;
        final free = box.maxWidth - sides * h;
        final gap = free < 168 + sides * 14 ? 10.0 : 14.0;
        final volume = (free - sides * gap).clamp(2 * h, 168.0);
        final width = sides * (h + gap) + volume;
        return SizedBox(
          width: width,
          height: h,
          child: PaGlassDrops(
            drops: [
              PaDrop.capsule(const Rect.fromLTWH(0, 0, h, h)),
              PaDrop.capsule(Rect.fromLTWH(h + gap, 0, volume, h)),
              if (home)
                PaDrop.capsule(Rect.fromLTWH(h + gap + volume + gap, 0, h, h)),
            ],
            child: Row(
              children: [
                RemoteKey(
                  key: const ValueKey('remote-back'),
                  icon: paBackIcon,
                  label: l.remoteBack,
                  size: h,
                  repeats: false,
                  onPress: () => _send(RemoteButton.back),
                ),
                SizedBox(width: gap),
                RemoteKey(
                  key: const ValueKey('remote-volume-down'),
                  icon: Icons.remove_rounded,
                  label: l.remoteVolumeDown,
                  size: h,
                  onPress: () => _send(RemoteButton.volumeDown),
                ),
                Expanded(
                  child: Icon(
                    Icons.volume_up_rounded,
                    size: 22,
                    color: KColors.textPrimary.withValues(alpha: .6),
                  ),
                ),
                RemoteKey(
                  key: const ValueKey('remote-volume-up'),
                  icon: Icons.add_rounded,
                  label: l.remoteVolumeUp,
                  size: h,
                  onPress: () => _send(RemoteButton.volumeUp),
                ),
                if (home) ...[
                  SizedBox(width: gap),
                  RemoteKey(
                    key: const ValueKey('remote-home'),
                    icon: Icons.home_rounded,
                    label: l.remoteHome,
                    size: h,
                    repeats: false,
                    onPress: () => _send(RemoteButton.home),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// At the end of the height when it fits, scrolls with a large text size.
class _Middle extends StatelessWidget {
  const _Middle({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      reverse: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 480,
              minHeight: box.maxHeight,
            ),
            child: child,
          ),
        ),
      ),
    ),
  );
}

/// What plays there, as the lamp of the page: its poster behind the header,
/// going into the dark under the words. Without a picture the TV itself
/// stands there, lit while it plays.
class _Picture extends StatelessWidget {
  const _Picture({
    required this.state,
    required this.height,
    this.half = false,
  });

  final RemoteState state;
  final double height;

  /// A wide window: the picture has the start half of it.
  final bool half;

  @override
  Widget build(BuildContext context) {
    final url = state.posterUrl;
    final bg = KColors.bgBase;
    final width = MediaQuery.sizeOf(context).width * (half ? .62 : 1);
    if (url == null || url.isEmpty) {
      final top = MediaQuery.paddingOf(context).top + 72;
      final room = height - top - (half ? 190 : 96);
      if (room < 72) return const SizedBox.shrink();
      return Positioned(
        left: 0,
        width: width,
        top: top,
        height: room,
        child: Center(
          child: DeviceArt(
            kind: SyncDeviceKind.tv,
            height: math.min(room, 190),
            lit: state.playing,
          ),
        ),
      );
    }
    return Positioned(
      left: 0,
      top: 0,
      width: width,
      height: height,
      child: ShaderMask(
        // Not only darker: gone, so that the light of the room goes on.
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => LinearGradient(
          begin: half ? Alignment.centerLeft : Alignment.topCenter,
          end: half ? Alignment.centerRight : Alignment.bottomCenter,
          colors: [
            for (final a in const [1.0, 1.0, .82, .42, .12, .0])
              bg.withValues(alpha: a),
          ],
          stops: const [0, .42, .58, .76, .9, 1],
        ).createShader(r),
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedSwitcher(
              duration: PaMotion.of(context).crossfadeArt.duration,
              child: SizedBox.expand(
                key: ValueKey(url),
                child: Artwork(
                  url: url,
                  seed: state.title,
                  style: ArtStyle.poster,
                ),
              ),
            ),
            // The header and the words read on any picture.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    for (final a in const [.45, .12, .1, .5, .82])
                      bg.withValues(alpha: a),
                  ],
                  stops: const [0, .22, .5, .74, 1],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
