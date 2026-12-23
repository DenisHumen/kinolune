// SPDX-License-Identifier: MPL-2.0
//
// «Настройки → Сервер → <сервер> → Синхронизация» (SYNC-023): this
// device's family syncs through the user's own server.
// One button for the owner; the other devices of the family then find the
// server by themselves.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_admin.dart';
import '../sync/device_sync.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/calm_error.dart';
import '../widgets/focusable.dart';
import 'server_setup_screen.dart' show serverErrorText;

/// Makes the server of [session] a device of this family.
Future<void> connectServerSync(
  DeviceSync sync,
  ServerSession session, {
  String? fingerprint,
}) async {
  final id = await session.serverId();
  final member = sync.devices().any((d) => d.id == id);
  await sync.connectServer(
    serverId: id,
    address: session.address,
    fingerprint: fingerprint,
    // A server of the family needs no code: only its address is kept.
    code: member ? '' : await session.syncInvite(),
  );
}

class ServerSyncSection extends StatefulWidget {
  const ServerSyncSection({super.key, required this.session, this.fingerprint});

  final ServerSession session;

  /// The pinned certificate of the source.
  final String? fingerprint;

  @override
  State<ServerSyncSection> createState() => _ServerSyncSectionState();
}

class _ServerSyncSectionState extends State<ServerSyncSection> {
  late final DeviceSync _sync = Services.read(context).sync;
  StreamSubscription<SyncEvent>? _events;
  String? _serverId;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!_sync.available) return;
    _events = _sync.events.listen((e) {
      if (e.kind == SyncEventKind.devicesChanged && mounted) setState(() {});
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    super.dispose();
  }

  SyncDevice? get _server =>
      _sync.devices().where((d) => d.id == _serverId).firstOrNull;

  Future<void> _load() async {
    try {
      final id = await widget.session.serverId();
      if (!mounted) return;
      setState(() => _serverId = id);
      // The server may have moved to another address since.
      if (_server != null) {
        await connectServerSync(
          _sync,
          widget.session,
          fingerprint: widget.fingerprint,
        );
      }
    } catch (e) {
      debugPrint('Server sync: $e');
    }
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await connectServerSync(
        _sync,
        widget.session,
        fingerprint: widget.fingerprint,
      );
    } catch (e) {
      if (!mounted) return;
      final l = context.l10n;
      setState(
        () => _error = switch (e) {
          SyncException(code: SyncErrorCode.serverInUse) =>
            l.serverSyncErrorInUse,
          SyncException(code: SyncErrorCode.notFound) =>
            l.serverSyncErrorUnreachable,
          ServerAdminException() => serverErrorText(l, e),
          _ => l.serverSyncErrorOther,
        },
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_sync.available || _serverId == null) return const SizedBox.shrink();
    final l = context.l10n;
    final theme = Theme.of(context);
    final server = _server;
    return Column(
      key: const ValueKey('server-sync'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 28),
        Text(l.serverSyncTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        if (server == null) ...[
          Text(
            l.serverSyncBody,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: KButton(
              key: const ValueKey('server-sync-connect'),
              icon: Icons.sync,
              label: l.serverSyncConnect,
              onPressed: _busy ? null : _connect,
            ),
          ),
        ] else
          Row(
            children: [
              Icon(
                server.online ? Icons.check_circle_outline : Icons.cloud_off,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    server.online ? l.serverSyncOn : l.serverSyncOffline,
                    key: const ValueKey('server-sync-state'),
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              ),
            ],
          ),
        if (_error case final e?)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: CalmErrorText(
              e,
              textKey: const ValueKey('server-sync-error'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
