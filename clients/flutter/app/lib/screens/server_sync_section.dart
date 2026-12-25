// SPDX-License-Identifier: MPL-2.0
//
// «Настройки → Сервер → <сервер> → Синхронизация» (SYNC-023): this
// device's family syncs through the user's own server.
// One button for the owner; the other devices of the family then find the
// server by themselves.

import 'dart:async';
import 'dart:io' show InternetAddress;

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_admin.dart';
import '../sync/device_sync.dart';
import '../widgets/calm_error.dart';
import '../widgets/device_art.dart';
import '../widgets/focusable.dart';
import '../widgets/thing_row.dart';
import 'server_setup_screen.dart' show serverErrorText;

/// Makes the server of [session] a device of this family.
Future<void> connectServerSync(
  DeviceSync sync,
  ServerSession session, {
  String? fingerprint,
}) async {
  // The code and the marks would be readable on the way.
  if (!_private(session.address)) {
    throw const SyncException(SyncErrorCode.insecure);
  }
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

/// TLS, or a server on this very device.
bool _private(String address) {
  final uri = Uri.tryParse(address);
  if (uri == null) return false;
  if (uri.isScheme('https')) return true;
  final ip = InternetAddress.tryParse(uri.host);
  return uri.host == 'localhost' || (ip?.isLoopback ?? false);
}

class ServerSyncSection extends StatefulWidget {
  const ServerSyncSection({
    super.key,
    required this.session,
    required this.revision,
    this.fingerprint,
  });

  final ServerSession session;

  /// Grows with every reload of the page: a section that could not ask the
  /// server tries again.
  final int revision;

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
  void didUpdateWidget(ServerSyncSection old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision &&
        _serverId == null &&
        _sync.available) {
      unawaited(_load());
    }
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
          SyncException(code: SyncErrorCode.insecure) =>
            l.serverSyncErrorInsecure,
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
        RowsHeading(l.serverSyncTitle),
        if (server == null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Text(l.serverSyncBody, style: rowDetailStyle(context)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('server-sync-connect'),
                icon: Icons.sync_rounded,
                label: l.serverSyncConnect,
                onPressed: _busy ? null : _connect,
              ),
            ),
          ),
        ] else
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
            child: Row(
              children: [
                // Who answers is lit, as every device (DSN-054).
                DeviceArt(
                  kind: SyncDeviceKind.server,
                  height: 44,
                  lit: server.online,
                ),
                const SizedBox(width: 14),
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
          ),
        if (_error case final e?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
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
