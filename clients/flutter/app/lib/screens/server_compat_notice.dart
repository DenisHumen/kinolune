// SPDX-License-Identifier: MPL-2.0
//
// «Обновите приложение до X» / «Обновите сервер» on the server screens
// (PKG-001, ADR-0212): the core compares this app's API window with the
// server's and, when they do not get along, reads the channel's signed
// releases.json to say who must update. The server's own check (its
// /health `compat`) adds «сервер устарел» for its administrator. Shows
// nothing when all is well or when the check fails.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';

/// The line to show for [c]; null when there is nothing to say.
String? serverCompatText(AppLocalizations l, ServerCompat c) {
  switch (c.app) {
    case ServerCompatAdvice.updateApp:
      final v = c.appVersion;
      return v == null
          ? l.serverCompatUpdateAppAny
          : l.serverCompatUpdateApp(v);
    case ServerCompatAdvice.updateServer:
      return l.serverCompatUpdateServer;
    case ServerCompatAdvice.compatible ||
        ServerCompatAdvice.aheadOfApps ||
        ServerCompatAdvice.unknown:
      break;
  }
  if (c.server == ServerCompatAdvice.updateServer) {
    final v = c.serverAppVersion;
    return v == null
        ? l.serverCompatUpdateServer
        : l.serverCompatServerOutdated(v);
  }
  return null;
}

/// Asks once per [address] and shows the advice, if any.
class ServerCompatNotice extends StatefulWidget {
  const ServerCompatNotice({
    super.key,
    required this.address,
    this.fingerprint,
  });

  final String address;
  final String? fingerprint;

  @override
  State<ServerCompatNotice> createState() => _ServerCompatNoticeState();
}

class _ServerCompatNoticeState extends State<ServerCompatNotice> {
  ServerCompat? _compat;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_ask()));
  }

  @override
  void didUpdateWidget(ServerCompatNotice old) {
    super.didUpdateWidget(old);
    if (old.address != widget.address) unawaited(_ask());
  }

  Future<void> _ask() async {
    if (!mounted) return;
    final link = Services.read(context).serverSetup;
    if (link == null) return;
    try {
      final c = await link.compat(
        widget.address,
        fingerprint: widget.fingerprint,
      );
      if (mounted) setState(() => _compat = c);
    } catch (e) {
      // Offline or not a server: the screen shows its own error.
      debugPrint('server compatibility not checked: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _compat;
    final text = c == null ? null : serverCompatText(context.l10n, c);
    if (text == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.system_update_outlined, color: KColors.statusWarning),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              key: const ValueKey('server-compat-advice'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: KColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
