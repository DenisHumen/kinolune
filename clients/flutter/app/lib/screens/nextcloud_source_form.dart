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
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import 'add_source_dialog.dart' show SourceErrorView;
import 'cloud_source_form.dart' show UrlOpener;
import '../widgets/calm_error.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/focusable.dart';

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
  final _passwordFocus = FocusNode(debugLabel: 'source-password');
  NextcloudLink? _link;
  NextcloudTicket? _ticket;
  BigInt? _handle;
  NextcloudAccount? _account;
  Timer? _poll;
  DateTime? _startedAt;
  bool _checking = false;
  bool _busy = false;
  bool _relinking = false;
  bool _submitted = false;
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
    _passwordFocus.dispose();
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
    if (_error?.code == SourceErrorCode.authFailed) {
      selectRefusedPassword(context, _appPassword, _passwordFocus);
    }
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
    setState(() {
      _submitted = true;
      _error = null;
    });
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
      if (!mounted || a == null || _handle != h) return;
      _poll?.cancel();
      _poll = null;
      _signedIn(a);
    } catch (e) {
      // Left in the meantime.
      if (_handle != h) return;
      // Access can still be granted in the browser.
      if (e is SourceException && e.passes) return;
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
      _submitted = true;
      _error = null;
    });
    if (_address.text.trim().isEmpty) return;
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
      // Added and then refused: that sign-in is over, a new one begins with
      // the address. Otherwise the same one can be pressed again.
      _fail(e, step: _handle == null ? _Step.address : _Step.signedIn);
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

  String _host(String url) => Uri.tryParse(url)?.host ?? url;

  Widget _addressField(AppLocalizations l, Key key, {bool first = false}) =>
      KField(
        fieldKey: key,
        label: l.nextcloudAddress,
        controller: _address,
        autofocus: first,
        enabled: !_busy,
        keyboardType: TextInputType.url,
        hint: l.nextcloudAddressHint,
        error: _submitted && _address.text.trim().isEmpty
            ? sourceFormErrorText(l, SourceFormError.urlEmpty)
            : null,
        onChanged: (_) {
          if (_submitted) setState(() {});
        },
        onSubmitted: first ? (_) => _busy ? null : _start() : null,
      );

  List<Widget> _addressStep(AppLocalizations l) => [
    _addressField(l, const ValueKey('nextcloud-address'), first: true),
    if (_busy) WaitingLine(l.nextcloudFinding),
  ];

  List<Widget> _trustStep(AppLocalizations l) => [
    FormNote(l.nextcloudUntrusted, icon: Icons.gpp_maybe_outlined),
    Fingerprint(
      _fingerprint ?? '',
      textKey: const ValueKey('nextcloud-fingerprint'),
    ),
  ];

  List<Widget> _waitingStep(AppLocalizations l) {
    final t = _ticket;
    return [
      WaitingSign(
        key: const ValueKey('nextcloud-waiting'),
        icon: Icons.open_in_browser_rounded,
        text: l.nextcloudWaiting,
      ),
      if (t != null) ...[
        Text(
          l.nextcloudFound(
            [
              t.version.isEmpty ? t.product : '${t.product} ${t.version}',
              _host(t.server),
            ].join(' · '),
          ),
          key: const ValueKey('nextcloud-found'),
          textAlign: TextAlign.center,
          style: rowDetailStyle(context),
        ),
        const SizedBox(height: 12),
        SelectableText(
          t.loginUrl,
          style: rowDetailStyle(context),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
      ],
    ];
  }

  List<Widget> _appPasswordStep(AppLocalizations l) => [
    if (_browserOff)
      FormNote(l.nextcloudBrowserOff, icon: Icons.info_outline_rounded),
    _addressField(l, const ValueKey('nextcloud-app-address')),
    KField(
      fieldKey: const ValueKey('nextcloud-login'),
      label: l.nextcloudLogin,
      controller: _login,
      enabled: !_busy,
    ),
    KField(
      fieldKey: const ValueKey('nextcloud-app-password'),
      label: l.nextcloudAppPassword,
      controller: _appPassword,
      focusNode: _passwordFocus,
      enabled: !_busy,
      secret: true,
      onSubmitted: (_) => _busy ? null : _signInWithAppPassword(),
    ),
  ];

  List<Widget> _signedInStep(AppLocalizations l) {
    final a = _account;
    if (a == null) return const [];
    return [
      ThingRow(
        key: const ValueKey('nextcloud-signed-in'),
        picture: const ThingPicture(icon: Icons.check_rounded),
        title: l.nextcloudSignedIn(a.displayName, _host(a.server)),
        detail: a.version.isEmpty ? null : '${a.product} ${a.version}',
      ),
      const SizedBox(height: 10),
      if (a.folders.isNotEmpty) ...[
        FormHeading(l.nextcloudFoldersTitle),
        for (final f in a.folders)
          ThingRow(
            key: ValueKey('nextcloud-folder-${f.path}'),
            picture: ThingPicture(
              icon: f.shared
                  ? Icons.folder_shared_outlined
                  : Icons.storage_outlined,
            ),
            title: f.path,
            detail: f.shared
                ? l.nextcloudFolderShared(f.detail)
                : l.nextcloudFolderExternal(f.detail),
          ),
        const SizedBox(height: 16),
      ],
      KField(
        fieldKey: const ValueKey('nextcloud-name'),
        label: l.addSourceDisplayName,
        controller: _name,
        enabled: !_busy,
        hint: '${a.product} · ${a.displayName}',
        onSubmitted: (_) => _busy ? null : _finish(),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final Widget? action = _editing
        ? FormAction(
            key: const ValueKey('nextcloud-save'),
            icon: Icons.check_rounded,
            busy: _busy,
            onPressed: _save,
            label: l.commonSave,
          )
        : switch (_step) {
            _Step.address => FormAction(
              key: const ValueKey('nextcloud-continue'),
              icon: Icons.open_in_browser_rounded,
              busy: _busy,
              onPressed: _start,
              label: l.nextcloudContinue,
            ),
            _Step.trust => FormAction(
              key: const ValueKey('nextcloud-trust'),
              icon: Icons.verified_user_outlined,
              busy: _busy,
              onPressed: _trust,
              label: l.nextcloudTrust,
            ),
            _Step.appPassword => FormAction(
              key: const ValueKey('nextcloud-sign-in'),
              icon: Icons.login_rounded,
              busy: _busy,
              onPressed: _signInWithAppPassword,
              label: l.nextcloudSignIn,
            ),
            _Step.signedIn => FormAction(
              key: const ValueKey('nextcloud-add'),
              icon: Icons.add_rounded,
              busy: _busy,
              onPressed: _finish,
              label: l.nextcloudAdd,
            ),
            _ => null,
          };

    // A server without the browser sign-in: an app password instead. While
    // the browser is waited for, its page can be opened once more.
    final Widget? other = _editing
        ? null
        : switch (_step) {
            _Step.address => Opacity(
              opacity: _busy ? .4 : 1,
              child: KButton(
                key: const ValueKey('nextcloud-use-app-password'),
                tall: true,
                onPressed: _busy ? null : _useAppPassword,
                label: l.nextcloudUseAppPassword,
              ),
            ),
            _Step.waiting => OverflowBar(
              spacing: 10,
              overflowSpacing: 10,
              children: [
                KButton(
                  key: const ValueKey('nextcloud-use-app-password'),
                  onPressed: _busy ? null : _useAppPassword,
                  label: l.nextcloudUseAppPassword,
                ),
                KButton(
                  key: const ValueKey('nextcloud-open-again'),
                  onPressed: _open,
                  icon: Icons.open_in_new_rounded,
                  label: l.nextcloudOpenAgain,
                ),
              ],
            ),
            _ => null,
          };

    return FormWindow(
      title: _editing
          ? l.sourcesEditTitle
          : sourceTypeLabel(l, SourceType.nextcloud),
      lead: _editing
          ? null
          : switch (_step) {
              _Step.address => l.nextcloudIntro,
              _Step.waiting => l.nextcloudBrowserHow,
              _Step.appPassword => l.nextcloudAppPasswordHow,
              _ => null,
            },
      place: _step,
      // Every step goes back to the address, which is still there.
      onBack: !_editing && _step != _Step.address
          ? () => setState(() {
              _stop();
              _busy = false;
              _error = null;
              _step = _Step.address;
            })
          : widget.onBack == null
          ? null
          : () {
              _stop();
              widget.onBack!();
            },
      locked:
          _step == _Step.adding ||
          _busy && (_step == _Step.trust || _step == _Step.appPassword),
      cancelKey: const ValueKey('nextcloud-cancel'),
      onCancel: () {
        _stop();
        Navigator.pop(context);
      },
      main: action,
      other: other,
      children: [
        if (_editing) ...[
          KField(
            fieldKey: const ValueKey('nextcloud-edit-name'),
            label: l.addSourceDisplayName,
            controller: _name,
            onSubmitted: (_) => _busy ? null : _save(),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: KButton(
              key: const ValueKey('nextcloud-relink'),
              onPressed: _busy ? null : _relink,
              icon: Icons.login_rounded,
              label: l.nextcloudRelink,
            ),
          ),
          const SizedBox(height: 10),
        ] else
          ...switch (_step) {
            _Step.address => _addressStep(l),
            _Step.trust => _trustStep(l),
            _Step.waiting => _waitingStep(l),
            _Step.appPassword => _appPasswordStep(l),
            _Step.signedIn => _signedInStep(l),
            _Step.adding => [WaitingLine(l.nextcloudAdding)],
          },
        if (_error case final e?)
          FormTrouble(
            child: e.code == SourceErrorCode.unsupported
                ? CalmErrorText(
                    l.nextcloudNotNextcloud,
                    textKey: const ValueKey('nextcloud-not-nextcloud'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  )
                : SourceErrorView(code: e.code, detail: e.detail),
          ),
        if (!_editing && _step != _Step.adding && _step != _Step.waiting)
          FormNote(l.nextcloudNote, icon: Icons.lock_outline_rounded, gap: 6),
      ],
    );
  }

  void _useAppPassword() {
    _stop();
    setState(() {
      _error = null;
      _step = _Step.appPassword;
    });
  }
}
