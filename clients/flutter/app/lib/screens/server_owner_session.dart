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
import '../widgets/form_window.dart';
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
  return showKForm<ServerSession>(
    context: context,
    maxWidth: 460,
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
    return FormWindow(
      key: const ValueKey('server-owner'),
      title: l.serverManageSignInTitle,
      lead: l.serverManageSignInBody,
      locked: _busy,
      main: FormAction(
        key: const ValueKey('server-owner-sign-in'),
        icon: Icons.login_rounded,
        label: l.serverManageSignIn,
        busy: _busy,
        onPressed: _signIn,
      ),
      children: [
        KField(
          fieldKey: const ValueKey('server-owner-user'),
          label: l.serverSetupOwnerName,
          controller: _user,
          enabled: !_busy,
        ),
        KField(
          fieldKey: const ValueKey('server-owner-password'),
          label: l.serverSetupPassword,
          controller: _password,
          enabled: !_busy,
          autofocus: true,
          secret: true,
          textInputAction: TextInputAction.done,
          gap: 4,
          onSubmitted: (_) => _busy ? null : unawaited(_signIn()),
        ),
        if (_error case final e?) ...[
          const SizedBox(height: 12),
          FormTrouble(
            child: CalmErrorText(
              e,
              textKey: const ValueKey('server-owner-error'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ],
    );
  }
}
