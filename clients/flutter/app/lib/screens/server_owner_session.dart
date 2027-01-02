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
/// [lead] says what the password is for, when not for managing the server.
Future<ServerSession?> ownerSession(
  BuildContext context,
  ManagedSource server, {
  String? lead,
}) async {
  final services = Services.read(context);
  final kept = services.serverSessions.of(serverSessionAddress(server.address));
  if (kept != null) return kept;
  if (services.serverSetup == null) return null;
  return showKForm<ServerSession>(
    context: context,
    maxWidth: 460,
    builder: (_) => _OwnerDialog(server: server, lead: lead),
  );
}

/// The owner's session for a person who has just signed in with [name] and
/// [password], and whether the server has no folders yet (SRV-029); null when
/// the person is not its owner, or when it cannot be asked: the sign-in itself
/// is done either way.
Future<({ServerSession session, bool empty})?> ownerAfterSignIn(
  AppServices services, {
  required String address,
  String? fingerprint,
  required String name,
  required String password,
}) async {
  final setup = services.serverSetup;
  if (setup == null) return null;
  ServerSession? session;
  try {
    session = await setup.signIn(
      address: address,
      fingerprint: fingerprint,
      name: name,
      password: password,
    );
    // Only an owner is told.
    final status = await session.status();
    services.serverSessions.keep(session);
    return (session: session, empty: status.libraries.isEmpty);
  } catch (e) {
    debugPrint('Session of the owner not opened: $e');
    // A session of somebody who may not manage the server is of no use.
    if (session != null) unawaited(_end(session));
    return null;
  }
}

Future<void> _end(ServerSession session) async {
  try {
    await session.signOut();
  } catch (_) {
    // It ends by itself.
  }
}

class _OwnerDialog extends StatefulWidget {
  const _OwnerDialog({required this.server, this.lead});

  final ManagedSource server;
  final String? lead;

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
      final session = await services.serverSetup!.signInToSource(
        sourceId: widget.server.id,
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
      lead: widget.lead ?? l.serverManageSignInBody,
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
