// SPDX-License-Identifier: MPL-2.0
//
// The phone as a remote (UI-050): the strip above the tabs while another
// device of this profile plays a title, and the full remote: artwork,
// timeline, play and skips, arrows with OK, volume, Back and Home.

import 'dart:async';

import 'package:flutter/services.dart';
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
import '../widgets/artwork.dart';
import 'remote_controller.dart';
import 'remote_protocol.dart';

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

class _Art extends StatelessWidget {
  const _Art({required this.state, required this.width, required this.height});

  final RemoteState state;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(width < 80 ? 8 : 18),
    child: SizedBox(
      width: width,
      height: height,
      child: Artwork(
        url: state.posterUrl,
        seed: state.title,
        style: ArtStyle.poster,
      ),
    ),
  );
}

/// «Играет на ТВ» above the tabs: the title, play or pause; a tap opens the
/// remote, a swipe puts the strip away until something else plays.
class RemoteMiniBar extends StatelessWidget {
  const RemoteMiniBar({super.key, required this.remote, required this.player});

  final RemoteController remote;
  final RemotePlayer player;

  static const double radius = 24;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final s = player.state;
    final theme = Theme.of(context).textTheme;
    return Dismissible(
      key: ValueKey('remote-mini-${player.deviceId}'),
      onDismissed: (_) => remote.hide(player),
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            const Positioned.fill(child: PlayerBarSurface(radius: radius)),
            InkWell(
              key: const ValueKey('remote-mini-open'),
              borderRadius: BorderRadius.circular(radius),
              onTap: () => openRemote(context, remote, player.deviceId),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        _Art(state: s, width: 30, height: 44),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                s.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l.castOnDevice(_device(l, player)),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.labelSmall?.copyWith(
                                  color: KColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        transportButton(
                          PlayerBarLayout.touch,
                          s.playing ? PlayerGlyph.pause : PlayerGlyph.play,
                          key: const ValueKey('remote-mini-play'),
                          tooltip: s.playing ? l.castPause : l.castPlay,
                          onPressed: () => remote.send(
                            player.deviceId,
                            RemoteCommand(
                              s.playing
                                  ? RemoteButton.pause
                                  : RemoteButton.play,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: _Ticking(
                          playing: s.playing,
                          builder: (_) => LinearProgressIndicator(
                            value: s.durationMs <= 0
                                ? 0
                                : player.positionAt(remote.now) / s.durationMs,
                            minHeight: 3,
                            backgroundColor: KColors.overlay(.16),
                            color: KColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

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

  Future<void> _send(RemoteButton button, {int ms = 0}) async {
    unawaited(HapticFeedback.selectionClick());
    final ok = await _c.send(_deviceId, RemoteCommand(button, ms: ms));
    if (ok || !mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.l10n.remoteUnreachable)));
  }

  @override
  Widget build(BuildContext context) {
    final p = _last;
    if (p == null) return const Scaffold();
    return Scaffold(
      key: const ValueKey('remote-screen'),
      backgroundColor: KColors.bgBase,
      body: SafeArea(
        child: Column(
          children: [
            _header(context, p),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => box.maxWidth > box.maxHeight
                    ? Row(
                        children: [
                          Expanded(child: _fit(box, _now(context, p, art: 96))),
                          Expanded(child: _fit(box, _keys(context, p))),
                        ],
                      )
                    : _fit(
                        box,
                        Column(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            _now(
                              context,
                              p,
                              art: (box.maxHeight - 480).clamp(96, 300),
                            ),
                            _keys(context, p),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// In the middle when it fits, scrolls with a large text size.
  Widget _fit(BoxConstraints box, Widget child) => SingleChildScrollView(
    child: ConstrainedBox(
      constraints: BoxConstraints(minHeight: box.maxHeight),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 480, minHeight: box.maxHeight),
          child: child is Column
              ? child
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [child],
                ),
        ),
      ),
    ),
  );

  Widget _header(BuildContext context, RemotePlayer p) {
    final l = context.l10n;
    final others = _c.players.where((o) => o.deviceId != _deviceId).toList();
    final name = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.tv_rounded, size: 18, color: KColors.textSecondary),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            _device(l, p),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        if (others.isNotEmpty)
          Icon(Icons.expand_more_rounded, color: KColors.textSecondary),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          sideButton(
            PlayerBarLayout.touch,
            key: const ValueKey('remote-close'),
            icon: Icons.keyboard_arrow_down_rounded,
            tooltip: l.remoteClose,
            onPressed: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: Center(
              child: others.isEmpty
                  ? name
                  : PopupMenuButton<String>(
                      key: const ValueKey('remote-devices'),
                      tooltip: l.remoteChooseDevice,
                      onSelected: (id) => setState(() {
                        _deviceId = id;
                        _last = _c[id] ?? _last;
                      }),
                      itemBuilder: (_) => [
                        for (final o in others)
                          PopupMenuItem(
                            key: ValueKey('remote-device-${o.deviceId}'),
                            value: o.deviceId,
                            child: Text(_device(l, o)),
                          ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: name,
                      ),
                    ),
            ),
          ),
          if (p.state.pad)
            sideButton(
              PlayerBarLayout.touch,
              key: const ValueKey('remote-home'),
              icon: Icons.home_outlined,
              tooltip: l.remoteHome,
              onPressed: () => _send(RemoteButton.home),
            )
          else
            const SizedBox(width: 44),
        ],
      ),
    );
  }

  /// What plays, the timeline and the transport.
  Widget _now(BuildContext context, RemotePlayer p, {required double art}) {
    final l = context.l10n;
    final s = p.state;
    final theme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Art(state: s, width: art * 2 / 3, height: art),
          const SizedBox(height: 16),
          Text(
            s.title,
            key: const ValueKey('remote-title'),
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: theme.titleLarge,
          ),
          if (s.subtitle case final line?) ...[
            const SizedBox(height: 4),
            Text(
              line,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.bodyMedium?.copyWith(color: KColors.textSecondary),
            ),
          ],
          const SizedBox(height: 8),
          _Ticking(
            playing: s.playing,
            builder: (_) => Scrubber(
              key: const ValueKey('remote-seek'),
              inline: true,
              position: Duration(milliseconds: p.positionAt(_c.now)),
              duration: Duration(milliseconds: s.durationMs),
              onSeek: (to) => _send(RemoteButton.seek, ms: to.inMilliseconds),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 20,
            children: [
              transportButton(
                PlayerBarLayout.touch,
                PlayerGlyph.back,
                key: const ValueKey('remote-skip-back'),
                label: '${remoteSkip.inSeconds}',
                tooltip: l.castBack(remoteSkip.inSeconds),
                onPressed: () =>
                    _send(RemoteButton.skip, ms: -remoteSkip.inMilliseconds),
              ),
              transportButton(
                PlayerBarLayout.touch,
                s.playing ? PlayerGlyph.pause : PlayerGlyph.play,
                key: const ValueKey('remote-play'),
                tooltip: s.playing ? l.castPause : l.castPlay,
                onPressed: () =>
                    _send(s.playing ? RemoteButton.pause : RemoteButton.play),
              ),
              transportButton(
                PlayerBarLayout.touch,
                PlayerGlyph.forward,
                key: const ValueKey('remote-skip-forward'),
                label: '${remoteSkip.inSeconds}',
                tooltip: l.castForward(remoteSkip.inSeconds),
                onPressed: () =>
                    _send(RemoteButton.skip, ms: remoteSkip.inMilliseconds),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The arrows with OK, and the column of volume and Back.
  Widget _keys(BuildContext context, RemotePlayer p) {
    final l = context.l10n;
    final side = [
      _HoldButton(
        key: const ValueKey('remote-volume-up'),
        icon: Icons.add_rounded,
        label: l.remoteVolumeUp,
        onPress: () => _send(RemoteButton.volumeUp),
      ),
      _HoldButton(
        key: const ValueKey('remote-back'),
        icon: Icons.arrow_back_rounded,
        label: l.remoteBack,
        repeats: false,
        onPress: () => _send(RemoteButton.back),
      ),
      _HoldButton(
        key: const ValueKey('remote-volume-down'),
        icon: Icons.remove_rounded,
        label: l.remoteVolumeDown,
        onPress: () => _send(RemoteButton.volumeDown),
      ),
    ];
    if (!p.state.pad) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 28,
        children: side.reversed.toList(),
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _Pad(onPress: _send),
        const SizedBox(width: 28),
        Column(mainAxisSize: MainAxisSize.min, spacing: 16, children: side),
      ],
    );
  }
}

/// The round pad: four arrows around OK.
class _Pad extends StatelessWidget {
  const _Pad({required this.onPress});

  final void Function(RemoteButton) onPress;

  static const double _size = 220;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    Widget arrow(
      Alignment at,
      IconData icon,
      String label,
      Key key,
      RemoteButton button,
    ) => Align(
      alignment: at,
      child: _HoldButton(
        key: key,
        icon: icon,
        label: label,
        size: 68,
        flat: true,
        onPress: () => onPress(button),
      ),
    );
    return Container(
      width: _size,
      height: _size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: KColors.overlay(.08),
        border: Border.all(color: KColors.overlay(.1)),
      ),
      child: Stack(
        children: [
          arrow(
            Alignment.topCenter,
            Icons.keyboard_arrow_up_rounded,
            l.remoteUp,
            const ValueKey('remote-up'),
            RemoteButton.up,
          ),
          arrow(
            Alignment.bottomCenter,
            Icons.keyboard_arrow_down_rounded,
            l.remoteDown,
            const ValueKey('remote-down'),
            RemoteButton.down,
          ),
          arrow(
            Alignment.centerLeft,
            Icons.keyboard_arrow_left_rounded,
            l.remoteLeft,
            const ValueKey('remote-left'),
            RemoteButton.left,
          ),
          arrow(
            Alignment.centerRight,
            Icons.keyboard_arrow_right_rounded,
            l.remoteRight,
            const ValueKey('remote-right'),
            RemoteButton.right,
          ),
          Center(
            child: _HoldButton(
              key: const ValueKey('remote-ok'),
              label: l.remoteOk,
              size: 80,
              strong: true,
              repeats: false,
              onPress: () => onPress(RemoteButton.ok),
            ),
          ),
        ],
      ),
    );
  }
}

/// A round key of the remote: works on touch down, as a real one, and goes
/// on while it is held.
class _HoldButton extends StatefulWidget {
  const _HoldButton({
    super.key,
    this.icon,
    required this.label,
    required this.onPress,
    this.size = 56,
    this.flat = false,
    this.strong = false,
    this.repeats = true,
  });

  final IconData? icon;
  final String label;
  final VoidCallback onPress;
  final double size;

  /// Without a circle of its own.
  final bool flat;

  /// The OK key.
  final bool strong;
  final bool repeats;

  @override
  State<_HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<_HoldButton> {
  Timer? _hold;
  bool _down = false;

  void _press() {
    widget.onPress();
    setState(() => _down = true);
    if (!widget.repeats) return;
    _hold = Timer(const Duration(milliseconds: 450), () {
      _hold = Timer.periodic(
        const Duration(milliseconds: 160),
        (_) => widget.onPress(),
      );
    });
  }

  void _release() {
    _hold?.cancel();
    if (mounted) setState(() => _down = false);
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rest = widget.strong ? .28 : (widget.flat ? 0.0 : .08);
    return Semantics(
      button: true,
      label: widget.label,
      onTap: widget.onPress,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _press(),
        onTapUp: (_) => _release(),
        onTapCancel: _release,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: widget.size,
          height: widget.size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: KColors.overlay(_down ? rest + .16 : rest),
          ),
          child: widget.icon == null
              ? Text(
                  widget.label,
                  textScaler: TextScaler.noScaling,
                  style: Theme.of(context).textTheme.titleMedium,
                )
              : Icon(widget.icon, size: 30, color: KColors.textPrimary),
        ),
      ),
    );
  }
}
