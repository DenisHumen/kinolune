// SPDX-License-Identifier: MPL-2.0
//
// SUB-043: what Home says once about the person's devices: cloud sync that
// went on by itself, with its switch, and a source here that the others have
// removed. One card at a time.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart' show FormMore, FormSwitch;
import '../widgets/k_panel.dart';
import '../widgets/thing_row.dart';
import 'cloud_sync_controller.dart';
import 'device_sync.dart';

class HomeOwnDevices extends StatefulWidget {
  const HomeOwnDevices({super.key});

  @override
  State<HomeOwnDevices> createState() => _HomeOwnDevicesState();
}

class _HomeOwnDevicesState extends State<HomeOwnDevices> {
  DeviceSync? _sync;
  StreamSubscription<SyncEvent>? _sub;
  List<LeftSource> _left = const [];
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final sync = Services.of(context).sync;
    if (identical(sync, _sync)) return;
    _sync = sync;
    unawaited(_sub?.cancel());
    _sub = sync.events.listen((e) {
      switch (e.kind) {
        case SyncEventKind.libraryChanged ||
            SyncEventKind.devicesChanged ||
            SyncEventKind.paired:
          unawaited(_read());
        default:
      }
    }, onError: (_) {});
    unawaited(_read());
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _read() async {
    final sync = _sync!;
    List<LeftSource> left;
    try {
      left = sync.available && sync.paired
          ? await sync.sourcesLeftHere()
          : const [];
    } catch (_) {
      return;
    }
    if (!mounted || (left.isEmpty && _left.isEmpty)) return;
    setState(() => _left = left);
  }

  Future<void> _answer(LeftSource source, {required bool remove}) async {
    if (_busy) return;
    final services = Services.read(context);
    setState(() => _busy = true);
    try {
      if (remove) {
        await services.deleteSource(source.sourceId);
      } else {
        await services.sync.keepSourceHere(source.sourceId);
      }
    } catch (e) {
      debugPrint('Source left here: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _read();
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: cloudSyncOfApp,
    builder: (context, cloud, _) => ListenableBuilder(
      listenable: Listenable.merge([cloud]),
      builder: (context, _) {
        final Widget card;
        if (cloud != null && (cloud.asks || cloud.waits)) {
          card = AccountStepCard(cloud: cloud);
        } else if (cloud != null && cloud.news != CloudNews.none) {
          card = CloudNewsCard(cloud: cloud);
        } else if (_left.firstOrNull case final source?) {
          card = _leftCard(context, source);
        } else {
          return const SizedBox.shrink();
        }
        final d = KDensity.of(context);
        return Padding(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            8,
            d.pageInsets.right,
            8,
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: card,
            ),
          ),
        );
      },
    ),
  );

  Widget _leftCard(BuildContext context, LeftSource source) {
    final l = context.l10n;
    return _Card(
      key: const ValueKey('home-left-source'),
      icon: Icons.folder_off_outlined,
      title: l.familyLeftSource(l.placeName(source.name)),
      body: l.familyLeftSourceBody,
      actions: [
        KButton(
          key: const ValueKey('home-left-remove'),
          label: l.familyLeftRemove,
          onPressed: _busy
              ? null
              : () => unawaited(_answer(source, remove: true)),
        ),
        KButton(
          key: const ValueKey('home-left-keep'),
          label: l.familyLeftKeep,
          onPressed: _busy
              ? null
              : () => unawaited(_answer(source, remove: false)),
        ),
      ],
    );
  }
}

/// SUB-051: what only the person can say: whether our backend may keep the
/// key that lets new devices in by themselves, and whether this device goes
/// from its own others to those of the account.
class AccountStepCard extends StatelessWidget {
  const AccountStepCard({super.key, required this.cloud});

  final CloudSyncController cloud;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (cloud.step == AccountStep.waiting) {
      return _Card(
        key: const ValueKey('account-waits'),
        icon: Icons.devices_rounded,
        title: l.findDevicesNobody,
        body: l.findDevicesNobodyPlus,
        actions: [
          KButton(
            key: const ValueKey('account-step-later'),
            label: l.familyJoinOfferLater,
            onPressed: cloud.later,
          ),
        ],
      );
    }
    final move = cloud.step == AccountStep.separate;
    return _Card(
      key: ValueKey(move ? 'account-move' : 'account-keys-ask'),
      icon: Icons.devices_rounded,
      title: move ? l.accountMoveTitle : l.accountKeysAsk,
      body: move ? l.accountMoveBody : l.accountKeysAskBody,
      actions: [
        KButton(
          key: const ValueKey('account-step-yes'),
          label: move ? l.accountMove : l.accountKeysOn,
          icon: Icons.check_rounded,
          onPressed: () => unawaited(move ? cloud.move() : cloud.agree()),
        ),
        KButton(
          key: const ValueKey('account-step-later'),
          label: l.familyJoinOfferLater,
          onPressed: cloud.later,
        ),
      ],
    );
  }
}

/// «Синхронизация через облако Kinolune+ включена», its switch and
/// «Понятно». Switched off here it stays off.
class CloudNewsCard extends StatelessWidget {
  const CloudNewsCard({super.key, required this.cloud});

  final CloudSyncController cloud;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return _Card(
      key: const ValueKey('cloud-news'),
      icon: Icons.cloud_done_outlined,
      title: l.cloudNewsTitle,
      body: cloud.keys
          ? l.cloudNewsBodyKeys
          : cloud.noKeys
          ? l.cloudNewsBody
          : '',
      row: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormSwitch(
            key: const ValueKey('cloud-news-switch'),
            title: l.accountCloudSync,
            // Asked about, it is as good as on: «Понятно» starts it.
            value: true,
            onChanged: (_) => unawaited(cloud.setEnabled(false)),
          ),
          if (cloud.keys)
            FormMore(
              title: l.sourcesErrorDetails,
              children: [
                Text(
                  l.cloudNewsKeysMore,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: KColors.textSecondary),
                ),
              ],
            ),
        ],
      ),
      actions: [
        KButton(
          key: const ValueKey('cloud-news-ok'),
          label: l.familyJoinOk,
          icon: Icons.check_rounded,
          onPressed: () => unawaited(cloud.newsRead()),
        ),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.row,
  });

  final IconData icon;
  final String title;
  final String body;
  final Widget? row;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return KPanel(
      borderRadius: BorderRadius.circular(d.panelRadius),
      padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ThingPicture(icon: icon, size: 40),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.titleMedium),
                if (body.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    body,
                    style: theme.bodyMedium?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ],
                if (row case final r?) ...[const SizedBox(height: 6), r],
                const SizedBox(height: 14),
                Wrap(spacing: 10, runSpacing: 10, children: actions),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
