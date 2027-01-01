// SPDX-License-Identifier: MPL-2.0
//
// Adding the user's own Kinolune server (SRV-006): the address, then the
// server answers with its version and the fingerprint of its certificate
// (the user trusts it once), then sign-in with a name and password. The
// core keeps only a refresh token. Editing saves the name as it is and signs
// in again for a new password, address or certificate. The server's libraries are then scanned into
// the library and shown like every other source. Over plain `http://` the
// password would cross the network readable: the form says so and signs in
// only after the user ticks that they understand (BUG-046).

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/discovery.dart';
import '../sources/kinolune_link.dart';
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../widgets/focusable.dart';
import '../widgets/plain_http_warning.dart';
import 'add_source_dialog.dart' show SourceErrorView;
import 'server_owner_session.dart' show ownerAfterSignIn;
import 'server_remote_section.dart' show askFamilyIn;
import 'server_setup_screen.dart' show openServerFolders, openServerSetup;
import 'server_sync_section.dart' show connectServerSync;
import '../widgets/form_window.dart';
import '../sources/server_admin.dart';

/// The add or edit form of the own Kinolune server; pops the saved source.
class KinoluneSourceForm extends StatefulWidget {
  const KinoluneSourceForm({
    super.key,
    this.initial,
    this.onBack,
    this.found,
    this.username,
    this.password,
  });

  final ManagedSource? initial;
  final VoidCallback? onBack;

  /// A server found on the network (SRV-021): its address is filled in and
  /// checked at once against the certificate it announced.
  final DiscoveredServer? found;

  /// Prefilled sign-in (the owner right after the setup).
  final String? username;
  final String? password;

  @override
  State<KinoluneSourceForm> createState() => _KinoluneSourceFormState();
}

class _KinoluneSourceFormState extends State<KinoluneSourceForm> {
  final _address = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode(debugLabel: 'source-password');
  final _name = TextEditingController();
  KinoluneServerInfo? _server;
  bool _busy = false;
  bool _submitted = false;

  /// The user ticked that the password goes over plain HTTP.
  bool _plainHttpOk = false;
  SourceException? _error;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final s = widget.initial;
    if (s != null) {
      _address.text = s.address;
      _user.text = s.username ?? '';
      _name.text = s.name;
    }
    final found = widget.found;
    if (found != null) {
      _address.text = found.address;
      _name.text = found.name;
      _user.text = widget.username ?? '';
      _password.text = widget.password ?? '';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _connect();
      });
    }
  }

  @override
  void dispose() {
    _passwordFocus.dispose();
    for (final c in [_address, _user, _password, _name]) {
      c.dispose();
    }
    super.dispose();
  }

  KinoluneLink? get _link => Services.read(context).kinolune;

  void _fail(Object e) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = e is SourceException
          ? e
          : SourceException(SourceErrorCode.other, '$e');
    });
    if (_error?.code == SourceErrorCode.authFailed) {
      selectRefusedPassword(context, _password, _passwordFocus);
    }
  }

  /// Editing begins with the name and the address. As long as the address is
  /// the old one there is nothing to sign in for: only the name is saved.
  bool get _nameOnly =>
      _editing &&
      _server == null &&
      _address.text.trim() == widget.initial!.address;

  Future<void> _rename() async {
    final s = widget.initial!;
    final name = _name.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await Services.read(context)
          .updateSource(s.id, draftOf(s, name: name.isEmpty ? null : name));
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _connect() async {
    final link = _link;
    if (link == null) {
      _fail(const SourceException(SourceErrorCode.unsupported));
      return;
    }
    setState(() {
      _submitted = true;
      _error = null;
    });
    if (_address.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _server = null;
      _plainHttpOk = false;
    });
    try {
      final server = await link.probe(_address.text.trim());
      // The certificate must be the one the server announced (SRV-004).
      final announced = widget.found?.fingerprint;
      if (announced != null &&
          server.fingerprint?.toLowerCase() != announced.toLowerCase()) {
        throw const SourceException(
          SourceErrorCode.certificateChanged,
          'the certificate is not the announced one',
        );
      }
      if (!mounted) return;
      if (await _setsUp(server) || !mounted) return;
      setState(() {
        _busy = false;
        _server = server;
      });
    } catch (e) {
      _fail(e);
    }
  }

  /// A server without an owner has nobody to sign in as: its setup opens
  /// instead (BUG-480; mDNS says it for a server found on the network, a
  /// typed address or a QR code does not). False: it has an owner, or does
  /// not say.
  Future<bool> _setsUp(KinoluneServerInfo server) async {
    final services = Services.read(context);
    final setup = services.serverSetup;
    if (setup == null || _editing || widget.username != null) return false;
    // The announcement has said already that it has an owner.
    if (widget.found?.fingerprint != null) return false;
    try {
      final probe = await setup.probe(
        server.address,
        fingerprint: server.fingerprint,
      );
      if (!probe.setupRequired) return false;
    } on ServerAdminException {
      return false;
    }
    if (!mounted) return true;
    final at = Uri.parse(server.address);
    await openServerSetup(
      context,
      widget.found ??
          DiscoveredServer(
            name: 'Kinolune', // l10n-ignore
            host: at.host,
            port: at.port,
            fingerprint: server.fingerprint,
          ),
    );
    if (!mounted) return true;
    final added = services.managedSources
        .where((m) => m.type.ownServer && m.address == server.address)
        .firstOrNull;
    if (added != null) {
      Navigator.of(context).pop(added);
    } else {
      setState(() => _busy = false);
    }
    return true;
  }

  Future<void> _signIn() async {
    final link = _link;
    final server = _server;
    if (link == null || server == null) return;
    if (_plainHttp(server) && !_plainHttpOk) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final name = _name.text.trim().isEmpty ? null : _name.text.trim();
    try {
      final services = Services.read(context);
      final initial = widget.initial;
      final saved = initial == null
          ? await link.signIn(
              address: server.address,
              fingerprint: server.fingerprint,
              username: _user.text.trim(),
              password: _password.text,
              name: name,
            )
          : await link.signInAgain(
              initial.id,
              address: server.address,
              fingerprint: server.fingerprint,
              username: _user.text.trim(),
              password: _password.text,
              name: name,
            );
      final shown = await services.addedMediaServer(saved);
      if (mounted) await askFamilyIn(context, saved.id);
      if (mounted && initial == null) await _asOwner(server, saved);
      if (mounted) Navigator.of(context).pop(shown);
    } catch (e) {
      _fail(e);
    }
  }

  /// The server at the address of [server], for its setup page.
  DiscoveredServer _asFound(KinoluneServerInfo server, String? name) {
    final at = Uri.parse(server.address);
    return widget.found ??
        DiscoveredServer(
          name: name ?? at.host,
          host: at.host,
          port: at.port,
          fingerprint: server.fingerprint,
        );
  }

  /// BUG-639: a new server, or one installed anew, has nobody to sign in as.
  /// Its setup makes the owner and puts it into the place of the old entry.
  void _setUp(KinoluneServerInfo server) {
    final name = _name.text.trim();
    final navigator = Navigator.of(context);
    navigator.pop();
    unawaited(
      openServerSetup(
        navigator.context,
        _asFound(server, name.isEmpty ? null : name),
      ),
    );
  }

  /// What only the owner gets. BUG-488: this device goes into the family of
  /// the server, so the history, the profiles and the other sources come with
  /// it; without that only the films would. SRV-029: a server without folders
  /// asks for them right away.
  Future<void> _asOwner(KinoluneServerInfo server, ManagedSource saved) async {
    final user = _user.text.trim();
    final services = Services.read(context);
    final owner = await ownerAfterSignIn(
      services,
      address: server.address,
      fingerprint: server.fingerprint,
      name: user,
      password: _password.text,
    );
    if (owner == null) return;
    if (services.sync.available) {
      try {
        await connectServerSync(
          services.sync,
          owner.session,
          fingerprint: server.fingerprint,
        );
      } catch (e) {
        // The page of the server offers it again and says why not.
        debugPrint('Sync through the server not connected: $e');
      }
    }
    if (!owner.empty || !mounted) return;
    await openServerFolders(
      context,
      _asFound(server, saved.name),
      session: owner.session,
      owner: user,
      sourceId: saved.id,
      version: server.version,
    );
  }

  /// No certificate: the server speaks plain HTTP.
  static bool _plainHttp(KinoluneServerInfo server) =>
      server.fingerprint == null;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final server = _server;
    final setup = server != null && server.setupRequired;
    final blocked =
        server != null && !setup && _plainHttp(server) && !_plainHttpOk;
    final nameOnly = _nameOnly;
    final name = KField(
      fieldKey: const ValueKey('kinolune-name'),
      label: l.addSourceDisplayName,
      controller: _name,
      enabled: !_busy,
      onSubmitted: nameOnly ? (_) => _busy ? null : _rename() : null,
    );
    return FormWindow(
      title: _editing
          ? l.sourcesEditTitle
          : widget.found?.name ?? sourceTypeLabel(l, SourceType.kinolune),
      place: server == null,
      // From the sign-in back to the address.
      onBack: server != null && widget.found == null
          ? () => setState(() {
              _server = null;
              _error = null;
            })
          : widget.onBack,
      locked: _busy,
      main: FormAction(
        key: const ValueKey('kinolune-submit'),
        icon: nameOnly
            ? Icons.check_rounded
            : server == null || setup
            ? Icons.arrow_forward_rounded
            : Icons.login_rounded,
        busy: _busy,
        onPressed: switch (server) {
          _ when blocked => null,
          _ when nameOnly => _rename,
          null => _connect,
          final s when setup => () => _setUp(s),
          _ => _signIn,
        },
        label: switch (server) {
          _ when nameOnly => l.commonSave,
          null => l.sourcesKinoluneConnect,
          _ when setup => l.serverSetupFoundAction,
          _ => l.sourcesJellyfinSignIn,
        },
      ),
      children: [
        if (_editing && server == null) name,
        KField(
          fieldKey: const ValueKey('kinolune-address'),
          label: l.sourcesFormUrl,
          controller: _address,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          hint: l.sourcesKinoluneAddressHint,
          error: _submitted && _address.text.trim().isEmpty
              ? sourceFormErrorText(l, SourceFormError.urlEmpty)
              : null,
          onChanged: (_) {
            if (_server != null || _editing || _submitted) {
              setState(() => _server = null);
            }
          },
          onSubmitted: (_) => _busy ? null : _connect(),
        ),
        if (nameOnly)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: KButton(
              key: const ValueKey('kinolune-relink'),
              onPressed: _busy ? null : _connect,
              icon: Icons.login_rounded,
              label: l.nextcloudRelink,
            ),
          ),
        if (server != null) ...[
          if (setup)
            FormNote(
              l.sourcesKinoluneNoOwner,
              key: const ValueKey('kinolune-no-owner'),
              icon: Icons.info_outline_rounded,
              gap: 10,
            ),
          FormNote(
            l.sourcesKinoluneFound(server.version),
            key: const ValueKey('kinolune-found'),
            icon: Icons.check_circle_outline_rounded,
            gap: 10,
          ),
          if (server.fingerprint == null && !setup)
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: PlainHttpWarning(
                key: const ValueKey('kinolune-plain-http'),
                acknowledged: _plainHttpOk,
                enabled: !_busy,
                onChanged: (v) => setState(() => _plainHttpOk = v),
              ),
            ),
          if (!setup) ...[
            KField(
              fieldKey: const ValueKey('kinolune-user'),
              label: l.sourcesSmbSetupUser,
              controller: _user,
              enabled: !_busy,
            ),
            KField(
              fieldKey: const ValueKey('kinolune-password'),
              label: l.sourcesSmbSetupPassword,
              controller: _password,
              focusNode: _passwordFocus,
              enabled: !_busy,
              secret: true,
              help: l.sourcesKinoluneTokenNote,
              onSubmitted: (_) => _busy || blocked ? null : _signIn(),
            ),
          ],
        ],
        if (_error case final e?)
          FormTrouble(
            child: SourceErrorView(code: e.code, detail: e.detail),
          ),
        // BUG-488: a person signs in with a name and a password. Whoever wants
        // to compare the certificate finds it here.
        if (server != null && (!setup || server.fingerprint != null))
          FormMore(
            rowKey: const ValueKey('kinolune-more'),
            title: l.sourcesMoreOptions,
            detail: server.fingerprint == null
                ? null
                : l.sourcesKinoluneFingerprint,
            open: _editing,
            children: [
              if (!setup) name,
              if (server.fingerprint case final fp?)
                Fingerprint(
                  fp,
                  textKey: const ValueKey('kinolune-fingerprint'),
                  title: l.sourcesKinoluneFingerprint,
                  how: l.sourcesKinoluneFingerprintHow,
                ),
            ],
          ),
      ],
    );
  }
}
