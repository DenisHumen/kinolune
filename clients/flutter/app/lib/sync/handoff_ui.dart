// SPDX-License-Identifier: MPL-2.0
//
// UI of the handoff between devices (SYNC-003): the toasts over the player
// ("Jump to 41:11?", "Paused: continues on TV") and the Home banner
// "Continue on this device".

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/playback.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/cards.dart' show KProgressBar;
import '../widgets/device_art.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/k_panel.dart';
import '../widgets/notice_capsule.dart';
import 'device_sync.dart';
import 'handoff.dart';

/// Wraps the player of one playback session: shows the handoff toasts,
/// sends a heartbeat when the app goes to the background and ends the
/// session when the player closes.
class HandoffScope extends StatefulWidget {
  const HandoffScope({
    super.key,
    required this.controller,
    required this.child,
    this.player,
    this.offerTimeout = const Duration(seconds: 12),
    this.noticeTimeout = const Duration(seconds: 4),
  });

  final HandoffController controller;
  final Widget child;

  /// What [HandoffController.begin] returned: only its session ends here.
  final Object? player;

  /// The offer hides by itself after this long (without declining it).
  final Duration offerTimeout;

  /// "Paused: continues on …" stays this long.
  final Duration noticeTimeout;

  @override
  State<HandoffScope> createState() => _HandoffScopeState();
}

class _HandoffScopeState extends State<HandoffScope>
    with WidgetsBindingObserver {
  Timer? _offerTimer;
  Timer? _noticeTimer;

  HandoffController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _c.offer.addListener(_onOffer);
    _c.pausedFor.addListener(_onNotice);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _c.beatNow();
    }
  }

  void _onOffer() {
    _offerTimer?.cancel();
    if (_c.offer.value != null) {
      _offerTimer = Timer(widget.offerTimeout, () => _c.offer.value = null);
    }
  }

  void _onNotice() {
    _noticeTimer?.cancel();
    if (_c.pausedFor.value != null) {
      _noticeTimer = Timer(
        widget.noticeTimeout,
        () => _c.pausedFor.value = null,
      );
    }
  }

  @override
  void dispose() {
    _offerTimer?.cancel();
    _noticeTimer?.cancel();
    _c.offer.removeListener(_onOffer);
    _c.pausedFor.removeListener(_onNotice);
    WidgetsBinding.instance.removeObserver(this);
    // The player (a child) has made its last progress report already.
    _c.end(player: widget.player);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final top = MediaQuery.paddingOf(context).top + 16;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned(
          top: top,
          left: 16,
          right: 16,
          child: Align(
            alignment: Alignment.topCenter,
            child: ValueListenableBuilder<HandoffOffer?>(
              valueListenable: _c.offer,
              builder: (context, offer, _) {
                if (offer != null) {
                  return HandoffToast(
                    key: const ValueKey('handoff-offer'),
                    title: l.devicesHandoffJumpTo(
                      formatClock(offer.positionMs),
                    ),
                    subtitle: l.devicesHandoffAhead(
                      offer.deviceName ?? l.devicesHandoffAnotherDevice,
                    ),
                    action: l.devicesHandoffJump,
                    onAction: _c.acceptOffer,
                    onClose: _c.dismissOffer,
                  );
                }
                return ValueListenableBuilder<String?>(
                  valueListenable: _c.pausedFor,
                  builder: (context, device, _) => device == null
                      ? const SizedBox.shrink()
                      : HandoffToast(
                          key: const ValueKey('handoff-paused'),
                          title: l.devicesHandoffPausedHere(device),
                        ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// A notice over the video.
class HandoffToast extends StatelessWidget {
  const HandoffToast({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
    this.onAction,
    this.onClose,
  });

  final String title;
  final String? subtitle;
  final String? action;
  final VoidCallback? onAction;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 520),
    child: NoticeCapsule(
      glassKey: const ValueKey('handoff-banner-glass'),
      leading: const NoticeSign(Icons.devices_rounded),
      title: title,
      titleLines: 2,
      detail: subtitle,
      detailLines: 2,
      hug: true,
      actions: [
        if (action case final words?)
          NoticeButton(
            key: const ValueKey('handoff-action'),
            label: words,
            name: words,
            main: true,
            onPressed: onAction,
          ),
      ],
      ends: [
        if (onClose != null)
          NoticeButton.close(
            key: const ValueKey('handoff-close'),
            name: MaterialLocalizations.of(context).closeButtonTooltip,
            onPressed: onClose,
          ),
      ],
    ),
  );
}

/// Home banner: a title another paired device plays right now, with
/// "Continue on this device". Hidden when nothing plays elsewhere, the
/// title is not in this library or it already plays here.
class HandoffBanner extends StatefulWidget {
  const HandoffBanner({super.key});

  @override
  State<HandoffBanner> createState() => _HandoffBannerState();
}

class _HandoffBannerState extends State<HandoffBanner> {
  String? _itemId;
  Future<LibraryItem?>? _item;

  /// Read once per title: a beat comes every second (SYNC-023).
  Future<LibraryItem?> _read(AppServices services, String id) {
    if (id != _itemId || _item == null) {
      _itemId = id;
      _item = services.library.item(id);
    }
    return _item!;
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final handoff = services.handoff;
    return ListenableBuilder(
      listenable: handoff,
      builder: (context, _) {
        final entry = handoff.elsewhere
            .where((e) => e.itemId != null && e.itemId != handoff.playingItemId)
            .firstOrNull;
        if (entry == null) return const SizedBox.shrink();
        return FutureBuilder<LibraryItem?>(
          key: ValueKey('handoff-${entry.itemId}'),
          future: _read(services, entry.itemId!),
          builder: (context, snap) {
            final item = snap.data;
            if (item == null) return const SizedBox.shrink();
            return _BannerCard(entry: entry, item: item);
          },
        );
      },
    );
  }
}

class _BannerCard extends StatelessWidget {
  const _BannerCard({required this.entry, required this.item});

  final RemotePlayback entry;
  final LibraryItem item;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final device = entry.deviceName ?? l.devicesHandoffAnotherDevice;
    final title = item.kind == ItemKind.episode
        ? '${episodeCode(l, item)}  ${item.title}'
        : item.title;
    final button = KButton(
      key: const ValueKey('handoff-continue'),
      icon: Icons.play_arrow_rounded,
      label: l.devicesHandoffContinueHere,
      onPressed: () => playVideo(context, item),
    );
    // The film on the screen it plays on now; the button brings it here.
    final there = DeviceArt(
      kind: SyncDeviceKind.tv,
      height: d.isTv ? 84 : 76,
      artUrl: item.backdropUrl ?? item.posterUrl,
      artSeed: item.id,
    );
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l.devicesHandoffPlayingOn(device),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: KColors.textSecondary,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '$title · ${formatClock(entry.positionMs)}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium,
        ),
        // SYNC-023: moves with the other device.
        if (entry.durationMs > 0) ...[
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: KProgressBar(
              key: const ValueKey('handoff-progress'),
              value: (entry.positionMs / entry.durationMs).clamp(0.0, 1.0),
            ),
          ),
        ],
      ],
    );
    return Padding(
      key: const ValueKey('handoff-banner'),
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        12,
        d.pageInsets.right,
        4,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: KPanel(
            borderRadius: BorderRadius.circular(d.panelRadius),
            padding: const EdgeInsets.all(16),
            child: LayoutBuilder(
              builder: (context, c) {
                if (c.maxWidth <
                    520 * MediaQuery.textScalerOf(context).scale(10) / 10) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          there,
                          const SizedBox(width: 16),
                          Expanded(child: text),
                        ],
                      ),
                      const SizedBox(height: 14),
                      button,
                    ],
                  );
                }
                return Row(
                  children: [
                    there,
                    const SizedBox(width: 18),
                    Expanded(child: text),
                    const SizedBox(width: 16),
                    button,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
