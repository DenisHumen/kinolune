// SPDX-License-Identifier: MPL-2.0
//
// The owner's session on the user's own server, from any screen (SRV-016):
// the one kept in memory since the last sign-in of this run, else a dialog
// asks for the owner's password.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/server_admin.dart';
import '../sources/source_manager.dart';
import '../widgets/calm_error.dart';
import '../widgets/k_overlays.dart';
import 'server_setup_screen.dart' show serverErrorText;

/// `https://host:port` of a stored address: the key of [ServerSessions].
String serverSessionAddress(String a) {
  final uri = Uri.tryParse(a);
  if (uri == null || !uri.hasScheme) return a;
  return '${uri.scheme}://${uri.host.contains(':') ? '[${uri.host}]' : uri.host}'
      ':${uri.hasPort ? uri.port : 8487}';
}

/// The owner's session on [server]; null when the user closed the dialog.
Future<ServerSession?> ownerSession(
  BuildContext context,
  ManagedSource server,
) async {
  final services = Services.read(context);
  final kept = services.serverSessions.of(serverSessionAddress(server.address));
  if (kept != null) return kept;
  if (services.serverSetup == null) return null;
  return showKDialog<ServerSession>(
    context: context,
    builder: (_) => _OwnerDialog(server: server),
  );
}

class _OwnerDialog extends StatefulWidget {
  const _OwnerDialog({required this.server});

  final ManagedSource server;

  @override
  State<_OwnerDialog> createState() => _OwnerDialogState();
}

class _OwnerDialogState extends State<_OwnerDialog> {
  late final _user = TextEditingController(text: widget.server.username ?? '');
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    final services = Services.read(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await services.serverSetup!.signIn(
        address: widget.server.address,
        fingerprint: widget.server.tlsPin,
        name: _user.text.trim(),
        password: _password.text,
      );
      services.serverSessions.keep(session);
      if (mounted) Navigator.of(context).pop(session);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = serverErrorText(context.l10n, e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return AlertDialog(
      key: const ValueKey('server-owner'),
      title: Text(l.serverManageSignInTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l.serverManageSignInBody),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('server-owner-user'),
              controller: _user,
              enabled: !_busy,
              autocorrect: false,
              decoration: InputDecoration(labelText: l.serverSetupOwnerName),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('server-owner-password'),
              controller: _password,
              enabled: !_busy,
              autofocus: true,
              obscureText: true,
              decoration: InputDecoration(labelText: l.serverSetupPassword),
              onSubmitted: (_) => _busy ? null : unawaited(_signIn()),
            ),
            if (_error case final e?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: CalmErrorText(
                  e,
                  textKey: const ValueKey('server-owner-error'),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          key: const ValueKey('server-owner-sign-in'),
          onPressed: _busy ? null : _signIn,
          child: Text(l.serverManageSignIn),
        ),
      ],
    );
  }
}
