// SPDX-License-Identifier: MPL-2.0
//
// Adding a Nextcloud (NET-025, ADR-0202). The user types only the server
// address; the core finds the server and its login page opens in the
// browser. The user signs in there (two-factor, SSO, whatever the server
// has) and allows access; this form waits and then shows who signed in
// and the folders shared with them and the external storages. No password
// is typed here. A server without the browser sign-in (ownCloud, or turned
// off) takes an app password; a self-signed certificate is shown by its
// fingerprint and trusted once. Editing changes the name or signs the
// source in again (a revoked app password).

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/nextcloud_link.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import 'add_source_dialog.dart' show SourceErrorView;
import 'cloud_source_form.dart' show UrlOpener;
import '../widgets/calm_error.dart';

enum _Step { address, trust, waiting, appPassword, signedIn, adding }

Future<bool> _launch(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// How the access shows in the user's Nextcloud security settings.
String nextcloudAppName() {
  final os = Platform.operatingSystem;
  final device = os.isEmpty ? '' : '${os[0].toUpperCase()}${os.substring(1)}';
  return device.isEmpty ? 'Kinolune' : 'Kinolune ($device)'; // l10n-ignore
}

/// The add or edit form of a Nextcloud source; pops the saved source.
class NextcloudSourceForm extends StatefulWidget {
  const NextcloudSourceForm({
    super.key,
    this.initial,
    this.onBack,
    this.openUrl = _launch,
    this.pollInterval = const Duration(seconds: 2),
    this.giveUpAfter = const Duration(minutes: 20),
  });

  final ManagedSource? initial;
  final VoidCallback? onBack;

  /// Opens the login page (tests replace it).
  final UrlOpener openUrl;

  /// How often the server is asked whether access was granted.
  final Duration pollInterval;

  /// The server forgets a sign-in after 20 minutes.
  final Duration giveUpAfter;

  @override
  State<NextcloudSourceForm> createState() => _NextcloudSourceFormState();
}

class _NextcloudSourceFormState extends State<NextcloudSourceForm> {
  final _address = TextEditingController();
  final _name = TextEditingController();
  final _login = TextEditingController();
  final _appPassword = TextEditingController();
  NextcloudLink? _link;
  NextcloudTicket? _ticket;
  BigInt? _handle;
  NextcloudAccount? _account;
  Timer? _poll;
  DateTime? _startedAt;
  bool _checking = false;
  bool _busy = false;
  bool _relinking = false;
  bool _browserOff = false;
  String? _pin;
  String? _fingerprint;
  _Step _step = _Step.address;
  SourceException? _error;

  bool get _editing => widget.initial != null && !_relinking;

  @override
  void initState() {
    super.initState();
    if (widget.initial case final s?) {
      _name.text = s.name;
      _address.text = s.address;
      _pin = s.tlsPin;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _link = Services.read(context).nextcloud;
  }

  @override
  void dispose() {
    _stop();
    _address.dispose();
    _name.dispose();
    _login.dispose();
    _appPassword.dispose();
    super.dispose();
  }

  /// Ends the sign-in at the core (cancel, back, closing the dialog).
  void _stop() {
    _poll?.cancel();
    _poll = null;
    final h = _handle;
    _handle = null;
    if (h != null) _link?.cancel(h);
  }

  void _fail(Object e, {_Step? step}) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (step != null) _step = step;
      _error = e is SourceException
          ? e
          : SourceException(SourceErrorCode.other, '$e');
    });
  }

  static bool _untrusted(SourceException e) => e.detail.toLowerCase().contains(
    'untrusted tls certificate',
  ); // l10n-ignore

  static bool _noBrowserSignIn(SourceException e) => e.detail
      .toLowerCase()
      .contains('browser sign-in is not available'); // l10n-ignore

  Future<void> _start() async {
    final link = _link;
    final address = _address.text.trim();
    if (link == null) {
      _fail(const SourceException(SourceErrorCode.unsupported));
      return;
    }
    if (address.isEmpty) return;
    _stop();
    setState(() {
      _busy = true;
      _error = null;
      _browserOff = false;
    });
    try {
      final ticket = await link.start(
        address,
        appName: nextcloudAppName(),
        tlsPin: _pin,
      );
      if (!mounted) {
        link.cancel(ticket.handle);
        return;
      }
      setState(() {
        _ticket = ticket;
        _handle = ticket.handle;
        _busy = false;
        _step = _Step.waiting;
      });
      _startedAt = DateTime.now();
      unawaited(_open());
      _poll = Timer.periodic(widget.pollInterval, (_) => _check(link));
    } on SourceException catch (e) {
      if (_untrusted(e)) {
        await _askTrust(link, address);
      } else if (_noBrowserSignIn(e)) {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _browserOff = true;
          _step = _Step.appPassword;
        });
      } else {
        _fail(e, step: _Step.address);
      }
    } catch (e) {
      _fail(e, step: _Step.address);
    }
  }

  Future<void> _askTrust(NextcloudLink link, String address) async {
    try {
      final fp = await link.fingerprint(address);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _fingerprint = fp;
        _step = _Step.trust;
      });
    } catch (e) {
      _fail(e, step: _Step.address);
    }
  }

  void _trust() {
    _pin = _fingerprint;
    unawaited(_start());
  }

  Future<void> _open() async {
    final t = _ticket;
    if (t == null) return;
    final uri = Uri.tryParse(t.loginUrl);
    if (uri != null) await widget.openUrl(uri);
  }

  Future<void> _check(NextcloudLink link) async {
    final h = _handle;
    if (h == null || _checking) return;
    if (DateTime.now().difference(_startedAt ?? DateTime.now()) >
        widget.giveUpAfter) {
      _stop();
      _fail(
        const SourceException(SourceErrorCode.timedOut),
        step: _Step.address,
      );
      return;
    }
    _checking = true;
    try {
      final a = await link.poll(h);
      if (!mounted || a == null) return;
      _poll?.cancel();
      _poll = null;
      _signedIn(a);
    } catch (e) {
      _stop();
      _fail(e, step: _Step.address);
    } finally {
      _checking = false;
    }
  }

  void _signedIn(NextcloudAccount a) {
    setState(() {
      _account = a;
      _busy = false;
      _error = null;
      _step = _Step.signedIn;
    });
    // Signing an existing source in again needs no more answers.
    if (_relinking) unawaited(_finish());
  }

  Future<void> _signInWithAppPassword() async {
    final link = _link;
    if (link == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final (handle, account) = await link.signInWithAppPassword(
        _address.text.trim(),
        _login.text.trim(),
        _appPassword.text,
        tlsPin: _pin,
      );
      if (!mounted) {
        link.cancel(handle);
        return;
      }
      _handle = handle;
      _signedIn(account);
    } on SourceException catch (e) {
      if (_untrusted(e)) {
        await _askTrust(link, _address.text.trim());
      } else {
        _fail(e);
      }
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _finish() async {
    final h = _handle;
    final link = _link;
    if (h == null || link == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _step = _Step.adding;
    });
    try {
      final name = _name.text.trim();
      final added = await link.finish(
        h,
        name: name.isEmpty || _relinking ? null : name,
        sourceId: _relinking ? widget.initial?.id : null,
      );
      _handle = null;
      if (!mounted) return;
      final saved = await Services.read(context).addedMediaServer(added);
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      _fail(e, step: _Step.signedIn);
    }
  }

  Future<void> _save() async {
    final s = widget.initial!;
    final services = Services.read(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final name = _name.text.trim();
      final saved = await services.updateSource(
        s.id,
        SourceDraft(
          type: SourceType.nextcloud,
          name: name.isEmpty ? s.name : name,
          address: s.address,
          username: s.username,
          tlsPin: s.tlsPin,
          scanIntoLibrary: s.scanIntoLibrary,
          autoScan: s.autoScan,
          sync: s.sync,
          lanName: s.lanName,
        ),
      );
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      _fail(e);
    }
  }

  void _relink() {
    setState(() {
      _relinking = true;
      _step = _Step.address;
    });
    unawaited(_start());
  }

  Widget _spinnerLine(String text, {Key? key}) => Row(
    key: key,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      const SizedBox.square(
        dimension: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      const SizedBox(width: 8),
      Flexible(child: Text(text)),
    ],
  );

  String _host(String url) => Uri.tryParse(url)?.host ?? url;

  List<Widget> _addressStep(BuildContext context) {
    final l = context.l10n;
    return [
      Text(l.nextcloudIntro),
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('nextcloud-address'),
        controller: _address,
        autofocus: true,
        enabled: !_busy,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: InputDecoration(
          labelText: l.nextcloudAddress,
          hintText: l.nextcloudAddressHint,
        ),
        onSubmitted: (_) => _busy ? null : _start(),
      ),
      if (_busy) ...[
        const SizedBox(height: 12),
        _spinnerLine(l.nextcloudFinding),
      ],
    ];
  }

  List<Widget> _trustStep(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return [
      Text(l.nextcloudUntrusted),
      const SizedBox(height: 8),
      SelectableText(
        _fingerprint ?? '',
        key: const ValueKey('nextcloud-fingerprint'),
        style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
      ),
    ];
  }

  List<Widget> _waitingStep(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final t = _ticket;
    return [
      if (t != null)
        Text(
          l.nextcloudFound(
            [
              t.version.isEmpty ? t.product : '${t.product} ${t.version}',
              _host(t.server),
            ].join(' · '),
          ),
          key: const ValueKey('nextcloud-found'),
          style: theme.textTheme.titleSmall,
        ),
      const SizedBox(height: 12),
      Text(l.nextcloudBrowserHow),
      const SizedBox(height: 16),
      _spinnerLine(
        l.nextcloudWaiting,
        key: const ValueKey('nextcloud-waiting'),
      ),
      const SizedBox(height: 8),
      Align(
        child: TextButton.icon(
          key: const ValueKey('nextcloud-open-again'),
          onPressed: _open,
          icon: const Icon(Icons.open_in_new),
          label: Text(l.nextcloudOpenAgain),
        ),
      ),
      if (t != null)
        SelectableText(
          t.loginUrl,
          style: theme.textTheme.bodySmall,
          textAlign: TextAlign.center,
        ),
    ];
  }

  List<Widget> _appPasswordStep(BuildContext context) {
    final l = context.l10n;
    return [
      if (_browserOff) ...[
        Text(l.nextcloudBrowserOff),
        const SizedBox(height: 8),
      ],
      Text(l.nextcloudAppPasswordHow),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('nextcloud-app-address'),
        controller: _address,
        enabled: !_busy,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: InputDecoration(labelText: l.nextcloudAddress),
      ),
      TextField(
        key: const ValueKey('nextcloud-login'),
        controller: _login,
        enabled: !_busy,
        autocorrect: false,
        decoration: InputDecoration(labelText: l.nextcloudLogin),
      ),
      TextField(
        key: const ValueKey('nextcloud-app-password'),
        controller: _appPassword,
        enabled: !_busy,
        obscureText: true,
        autocorrect: false,
        decoration: InputDecoration(labelText: l.nextcloudAppPassword),
        onSubmitted: (_) => _busy ? null : _signInWithAppPassword(),
      ),
    ];
  }

  List<Widget> _signedInStep(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final a = _account;
    if (a == null) return const [];
    return [
      Text(
        l.nextcloudSignedIn(a.displayName, _host(a.server)),
        key: const ValueKey('nextcloud-signed-in'),
        style: theme.textTheme.titleSmall,
      ),
      if (a.version.isNotEmpty)
        Text('${a.product} ${a.version}', style: theme.textTheme.bodySmall),
      if (a.folders.isNotEmpty) ...[
        const SizedBox(height: 12),
        Text(l.nextcloudFoldersTitle, style: theme.textTheme.labelLarge),
        for (final f in a.folders)
          ListTile(
            key: ValueKey('nextcloud-folder-${f.path}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              f.shared ? Icons.folder_shared_outlined : Icons.storage_outlined,
            ),
            title: Text(f.path),
            subtitle: Text(
              f.shared
                  ? l.nextcloudFolderShared(f.detail)
                  : l.nextcloudFolderExternal(f.detail),
            ),
          ),
      ],
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('nextcloud-name'),
        controller: _name,
        enabled: !_busy,
        decoration: InputDecoration(
          labelText: l.addSourceDisplayName,
          hintText: '${a.product} · ${a.displayName}',
        ),
        onSubmitted: (_) => _busy ? null : _finish(),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    const gap = SizedBox(height: 12);
    final title = _editing
        ? l.sourcesEditTitle
        : '${l.addSourceTitle}: ${sourceTypeLabel(l, SourceType.nextcloud)}';

    final fields = <Widget>[
      if (_editing) ...[
        TextField(
          key: const ValueKey('nextcloud-edit-name'),
          controller: _name,
          decoration: InputDecoration(labelText: l.addSourceDisplayName),
          onSubmitted: (_) => _busy ? null : _save(),
        ),
        gap,
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('nextcloud-relink'),
            onPressed: _busy ? null : _relink,
            icon: const Icon(Icons.login),
            label: Text(l.nextcloudRelink),
          ),
        ),
      ] else
        ...switch (_step) {
          _Step.address => _addressStep(context),
          _Step.trust => _trustStep(context),
          _Step.waiting => _waitingStep(context),
          _Step.appPassword => _appPasswordStep(context),
          _Step.signedIn => _signedInStep(context),
          _Step.adding => [_spinnerLine(l.nextcloudAdding)],
        },
      if (!_editing && _step != _Step.adding) ...[
        gap,
        Text(l.nextcloudNote, style: theme.textTheme.bodySmall),
      ],
      if (_error case final e?) ...[
        gap,
        if (e.code == SourceErrorCode.unsupported)
          CalmErrorText(
            l.nextcloudNotNextcloud,
            textKey: const ValueKey('nextcloud-not-nextcloud'),
            style: theme.textTheme.bodyMedium,
          )
        else
          SourceErrorView(code: e.code, detail: e.detail),
      ],
    ];

    final Widget? action = _editing
        ? FilledButton(
            key: const ValueKey('nextcloud-save'),
            onPressed: _busy ? null : _save,
            child: Text(l.commonSave),
          )
        : switch (_step) {
            _Step.address => FilledButton(
              key: const ValueKey('nextcloud-continue'),
              onPressed: _busy ? null : _start,
              child: Text(l.nextcloudContinue),
            ),
            _Step.trust => FilledButton(
              key: const ValueKey('nextcloud-trust'),
              onPressed: _busy ? null : _trust,
              child: Text(l.nextcloudTrust),
            ),
            _Step.appPassword => FilledButton(
              key: const ValueKey('nextcloud-sign-in'),
              onPressed: _busy ? null : _signInWithAppPassword,
              child: Text(l.nextcloudSignIn),
            ),
            _Step.signedIn => FilledButton(
              key: const ValueKey('nextcloud-add'),
              onPressed: _busy ? null : _finish,
              child: Text(l.nextcloudAdd),
            ),
            _ => null,
          };

    // A server without the browser sign-in: an app password instead.
    final Widget? alternative =
        !_editing && (_step == _Step.address || _step == _Step.waiting)
        ? TextButton(
            key: const ValueKey('nextcloud-use-app-password'),
            onPressed: _busy
                ? null
                : () {
                    _stop();
                    setState(() {
                      _error = null;
                      _step = _Step.appPassword;
                    });
                  },
            child: Text(l.nextcloudUseAppPassword),
          )
        : null;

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
                  onPressed: _step == _Step.adding
                      ? null
                      : () {
                          _stop();
                          widget.onBack!();
                        },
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
              ?alternative,
              TextButton(
                key: const ValueKey('nextcloud-cancel'),
                onPressed: () {
                  _stop();
                  Navigator.pop(context);
                },
                child: Text(l.commonCancel),
              ),
              ?action,
            ],
          ),
        ),
      ],
    );
  }
}
