// SPDX-License-Identifier: MPL-2.0
//
// Adding the user's own Kinolune server (SRV-006): the address, then the
// server answers with its version and the fingerprint of its certificate
// (the user trusts it once), then sign-in with a name and password. The
// core keeps only a refresh token. Editing signs in again (a new password,
// address or certificate). The server's libraries are then scanned into
// the library and shown like every other source. Over plain `http://` the
// password would cross the network readable: the form says so and signs in
// only after the user ticks that they understand (BUG-046).

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/discovery.dart';
import '../sources/kinolune_link.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../widgets/plain_http_warning.dart';
import 'add_source_dialog.dart' show SourceErrorView;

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
  final _name = TextEditingController();
  KinoluneServerInfo? _server;
  bool _busy = false;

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
  }

  Future<void> _connect() async {
    final link = _link;
    if (link == null) {
      _fail(const SourceException(SourceErrorCode.unsupported));
      return;
    }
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
          SourceErrorCode.hostKeyChanged,
          'the certificate is not the announced one',
        );
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _server = server;
      });
    } catch (e) {
      _fail(e);
    }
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
      if (mounted) Navigator.of(context).pop(shown);
    } catch (e) {
      _fail(e);
    }
  }

  /// No certificate: the server speaks plain HTTP.
  static bool _plainHttp(KinoluneServerInfo server) =>
      server.fingerprint == null;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final server = _server;
    final blocked = server != null && _plainHttp(server) && !_plainHttpOk;
    const gap = SizedBox(height: 12);
    final title = _editing
        ? l.sourcesEditTitle
        : '${l.addSourceTitle}: ${sourceTypeLabel(l, SourceType.kinolune)}';

    final fields = <Widget>[
      TextField(
        key: const ValueKey('kinolune-address'),
        controller: _address,
        enabled: !_busy,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: l.sourcesFormUrl,
          hintText: l.sourcesKinoluneAddressHint,
        ),
        onChanged: (_) {
          if (_server != null) setState(() => _server = null);
        },
        onSubmitted: (_) => _busy ? null : _connect(),
      ),
      if (server != null) ...[
        gap,
        Text(
          l.sourcesKinoluneFound(server.version),
          key: const ValueKey('kinolune-found'),
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: 8),
        if (server.fingerprint case final fp?) ...[
          Text(l.sourcesKinoluneFingerprint, style: theme.textTheme.labelLarge),
          SelectableText(
            fp,
            key: const ValueKey('kinolune-fingerprint'),
            style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
          ),
          const SizedBox(height: 4),
          Text(
            l.sourcesKinoluneFingerprintHow,
            style: theme.textTheme.bodySmall,
          ),
        ] else
          PlainHttpWarning(
            key: const ValueKey('kinolune-plain-http'),
            acknowledged: _plainHttpOk,
            enabled: !_busy,
            onChanged: (v) => setState(() => _plainHttpOk = v),
          ),
        gap,
        TextField(
          key: const ValueKey('kinolune-user'),
          controller: _user,
          enabled: !_busy,
          autocorrect: false,
          decoration: InputDecoration(labelText: l.addSourceUsername),
        ),
        gap,
        TextField(
          key: const ValueKey('kinolune-password'),
          controller: _password,
          enabled: !_busy,
          obscureText: true,
          decoration: InputDecoration(labelText: l.addSourcePassword),
          onSubmitted: (_) => _busy || blocked ? null : _signIn(),
        ),
        const SizedBox(height: 8),
        Text(l.sourcesKinoluneTokenNote, style: theme.textTheme.bodySmall),
        gap,
        TextField(
          key: const ValueKey('kinolune-name'),
          controller: _name,
          enabled: !_busy,
          decoration: InputDecoration(labelText: l.addSourceDisplayName),
        ),
      ],
      if (_error case final e?) ...[
        gap,
        SourceErrorView(code: e.code, detail: e.detail),
      ],
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.onBack == null ? 24 : 8,
            20,
            24,
            8,
          ),
          child: Row(
            children: [
              if (widget.onBack != null)
                IconButton(
                  tooltip: l.commonBack,
                  onPressed: _busy ? null : widget.onBack,
                  icon: const Icon(Icons.arrow_back),
                ),
              Expanded(
                child: Text(title, style: theme.textTheme.headlineSmall),
              ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: fields,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(l.commonCancel),
              ),
              FilledButton(
                key: const ValueKey('kinolune-submit'),
                onPressed: _busy || blocked
                    ? null
                    : (server == null ? _connect : _signIn),
                child: Text(
                  server == null
                      ? l.sourcesKinoluneConnect
                      : l.sourcesJellyfinSignIn,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
