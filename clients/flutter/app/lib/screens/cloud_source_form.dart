// SPDX-License-Identifier: MPL-2.0
//
// Adding a cloud storage (NET-017) in the simple «Добавить» flow, in the
// step-by-step style of the SMB setup (UI-028/UI-042):
//
// * Google Drive, OneDrive, Dropbox — one button opens the browser; the
//   user signs in there and allows read-only access; the form waits for
//   the browser to come back (a loopback address on this device, or the
//   `kinolune://oauth` link on Android with an own client registered for
//   it), then offers an optional folder and adds the source. No password
//   is typed into the app. «Дополнительно» takes the user's own client id
//   when this build has none.
// * MEGA — e-mail and password (and the 2FA code when the account has it),
//   or a public folder/file link with its key. The password is used for
//   the sign-in only; the core keeps the session.
//
// Editing changes the name; the sign-in stays.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/cloud_link.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import 'add_source_dialog.dart' show SourceErrorView;
import '../widgets/form_window.dart';
import '../widgets/liquid_tabs.dart';
import '../widgets/focusable.dart';

enum _Step { start, waiting, signedIn, adding }

enum _MegaMode { account, link }

/// Opens [url] in the browser; false when that is not possible.
typedef UrlOpener = Future<bool> Function(Uri url);

Future<bool> _launch(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// The add or edit form of a cloud source; pops the saved source.
class CloudSourceForm extends StatefulWidget {
  const CloudSourceForm({
    super.key,
    required this.type,
    this.initial,
    this.onBack,
    this.openUrl = _launch,
  });

  final SourceType type;
  final ManagedSource? initial;
  final VoidCallback? onBack;

  /// Opens the sign-in page (tests replace it).
  final UrlOpener openUrl;

  @override
  State<CloudSourceForm> createState() => _CloudSourceFormState();
}

class _CloudSourceFormState extends State<CloudSourceForm> {
  final _name = TextEditingController();
  final _folder = TextEditingController();
  final _clientId = TextEditingController();
  final _clientSecret = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode(debugLabel: 'source-password');
  final _mfa = TextEditingController();
  final _mfaFocus = FocusNode(debugLabel: 'source-mfa');
  final _megaLink = TextEditingController();

  CloudLink? _link;
  CloudAuth? _auth;
  StreamSubscription<String>? _redirects;
  _Step _step = _Step.start;
  _MegaMode _megaMode = _MegaMode.account;
  bool _busy = false;
  bool _needMfa = false;
  bool _cancelled = false;

  /// Android with an own client registered for `kinolune://oauth`.
  bool _appRedirect = false;
  String _account = '';
  SourceException? _error;

  bool get _editing => widget.initial != null;
  bool get _mega => widget.type == SourceType.mega;

  CloudProvider? get _provider =>
      _link?.providers().where((p) => p.type == widget.type).firstOrNull;

  @override
  void initState() {
    super.initState();
    if (widget.initial case final s?) _name.text = s.name;
    // The action button follows what is filled in.
    for (final c in [_email, _password, _megaLink, _clientId]) {
      c.addListener(_changed);
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _link = Services.read(context).cloud;
  }

  @override
  void dispose() {
    _stop();
    _passwordFocus.dispose();
    _mfaFocus.dispose();
    for (final c in [
      _name,
      _folder,
      _clientId,
      _clientSecret,
      _email,
      _password,
      _mfa,
      _megaLink,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Ends a browser sign-in at the core (cancel, back, closing the dialog).
  void _stop() {
    unawaited(_redirects?.cancel());
    _redirects = null;
    final a = _auth;
    _auth = null;
    if (a != null) _link?.cancel(a.handle);
  }

  void _fail(Object e) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (e is CloudSignInCancelled) {
        _cancelled = true;
        _step = _Step.start;
        return;
      }
      _error = e is SourceException
          ? e
          : SourceException(SourceErrorCode.other, '$e');
    });
    if (_mega && _error?.code == SourceErrorCode.authFailed) {
      // Once the code is asked for, the password was right.
      _needMfa
          ? selectRefusedPassword(context, _mfa, _mfaFocus)
          : selectRefusedPassword(context, _password, _passwordFocus);
    }
  }

  String? _text(TextEditingController c) {
    final t = c.text.trim();
    return t.isEmpty ? null : t;
  }

  // Browser sign-in -------------------------------------------------------

  Future<void> _signIn() async {
    final link = _link;
    if (link == null) {
      _fail(const SourceException(SourceErrorCode.unsupported));
      return;
    }
    _stop();
    setState(() {
      _busy = true;
      _cancelled = false;
      _error = null;
    });
    CloudAuth? mine;
    try {
      final appRedirect = _appRedirect && _text(_clientId) != null;
      final auth = await link.start(
        widget.type,
        clientId: _text(_clientId),
        clientSecret: _text(_clientSecret),
        appRedirect: appRedirect,
      );
      if (!mounted) {
        link.cancel(auth.handle);
        return;
      }
      _auth = mine = auth;
      setState(() {
        _busy = false;
        _step = _Step.waiting;
      });
      if (appRedirect) {
        // The browser comes back through `kinolune://oauth` (app_links).
        _redirects = CloudRedirects.stream.listen((r) => _complete(link, r));
        await _open(auth);
        return;
      }
      await _open(auth);
      final account = await link.wait(auth.handle);
      if (identical(_auth, mine)) _signedIn(account);
    } catch (e) {
      // Left with «Back»: the sign-in it belongs to is over.
      if (mine != null && !identical(_auth, mine)) return;
      if (_step == _Step.signedIn) return;
      _fail(e);
      if (mounted && _error != null) setState(() => _step = _Step.start);
    }
  }

  Future<void> _open(CloudAuth auth) async {
    final opened = await widget.openUrl(Uri.parse(auth.url));
    if (!opened && mounted) {
      _fail(const SourceException(SourceErrorCode.unsupported));
    }
  }

  Future<void> _complete(CloudLink link, String redirect) async {
    final a = _auth;
    if (a == null || _step != _Step.waiting) return;
    try {
      _signedIn(await link.complete(a.handle, redirect));
    } catch (e) {
      _fail(e);
    }
  }

  void _signedIn(String account) {
    if (!mounted) return;
    setState(() {
      _account = account;
      _busy = false;
      _error = null;
      _step = _Step.signedIn;
    });
  }

  Future<void> _finish() async {
    final link = _link;
    final a = _auth;
    if (link == null || a == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _step = _Step.adding;
    });
    try {
      final added = await link.finish(
        a.handle,
        name: _text(_name),
        folder: _text(_folder),
      );
      _auth = null;
      await _done(added);
    } catch (e) {
      _fail(e);
      if (mounted) setState(() => _step = _Step.signedIn);
    }
  }

  // MEGA ------------------------------------------------------------------

  Future<void> _addMega() async {
    final link = _link;
    if (link == null) {
      _fail(const SourceException(SourceErrorCode.unsupported));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ManagedSource added;
      if (_megaMode == _MegaMode.link) {
        added = await link.addMegaLink(
          _megaLink.text.trim(),
          name: _text(_name),
        );
      } else {
        added = await link.addMega(
          email: _email.text.trim(),
          password: _password.text,
          mfa: _needMfa ? _text(_mfa) : null,
          name: _text(_name),
          folder: _text(_folder),
        );
      }
      await _done(added);
    } on CloudMfaRequired {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _needMfa = true;
      });
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _done(ManagedSource added) async {
    if (!mounted) return;
    final saved = await Services.read(context).addedMediaServer(added);
    if (mounted) Navigator.of(context).pop(saved);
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
          type: s.type,
          name: name.isEmpty ? s.name : name,
          address: s.address,
          username: s.username,
          scanIntoLibrary: s.scanIntoLibrary,
          autoScan: s.autoScan,
        ),
      );
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      _fail(e);
    }
  }

  // Layout ----------------------------------------------------------------

  Widget _folderField(AppLocalizations l) => KField(
    fieldKey: const ValueKey('cloud-folder'),
    label: l.sourcesCloudFolder,
    controller: _folder,
    help: l.sourcesCloudFolderHelper,
  );

  Widget _nameField(AppLocalizations l) => KField(
    fieldKey: const ValueKey('cloud-name'),
    label: l.addSourceDisplayName,
    controller: _name,
  );

  List<Widget> _oauthFields(AppLocalizations l, String cloud) {
    final configured = _provider?.configured ?? false;
    return switch (_step) {
      _Step.start => [
        if (_cancelled)
          FormNote(
            l.sourcesCloudCancelled,
            key: const ValueKey('cloud-cancelled'),
            icon: Icons.info_outline_rounded,
          ),
        if (!configured)
          FormNote(
            l.sourcesCloudNoClient(cloud),
            key: const ValueKey('cloud-no-client'),
            icon: Icons.info_outline_rounded,
          ),
        FormNote(l.sourcesCloudReadOnly, icon: Icons.lock_outline_rounded),
        FormMore(
          rowKey: const ValueKey('cloud-advanced'),
          open: !configured,
          title: l.sourcesFormAdvanced,
          detail: l.sourcesMoreCloud,
          children: [
            KField(
              fieldKey: const ValueKey('cloud-client-id'),
              label: l.sourcesCloudOwnClient,
              controller: _clientId,
              help: l.sourcesCloudOwnClientHelper,
            ),
            if (widget.type == SourceType.gdrive)
              KField(
                fieldKey: const ValueKey('cloud-client-secret'),
                label: l.sourcesCloudOwnSecret,
                controller: _clientSecret,
                secret: true,
              ),
            if (Platform.isAndroid && _clientId.text.trim().isNotEmpty)
              FormSwitch(
                key: const ValueKey('cloud-app-redirect'),
                value: _appRedirect,
                onChanged: (v) => setState(() => _appRedirect = v),
                title: l.sourcesCloudAppRedirect,
              ),
          ],
        ),
      ],
      _Step.waiting => [
        WaitingSign(
          icon: Icons.open_in_browser_rounded,
          text: l.sourcesCloudWaiting,
        ),
        const SizedBox(height: 10),
      ],
      _Step.signedIn => [
        FormNote(
          l.sourcesCloudSignedIn(_account),
          key: const ValueKey('cloud-account'),
          icon: Icons.check_circle_outline_rounded,
        ),
        _folderField(l),
        _nameField(l),
      ],
      _Step.adding => [WaitingLine(l.sourcesCloudAdding)],
    };
  }

  List<Widget> _megaFields(AppLocalizations l) => [
    Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: LiquidTabs(
          key: const ValueKey('cloud-mega-mode'),
          children: [
            for (final (mode, label) in [
              (_MegaMode.account, l.sourcesCloudMegaAccount),
              (_MegaMode.link, l.sourcesCloudMegaLink),
            ])
              LiquidTab(
                label: label,
                selected: _megaMode == mode,
                onTap: () {
                  if (_busy) return;
                  setState(() {
                    _megaMode = mode;
                    _error = null;
                  });
                },
              ),
          ],
        ),
      ),
    ),
    if (_megaMode == _MegaMode.account) ...[
      KField(
        fieldKey: const ValueKey('cloud-mega-email'),
        label: l.sourcesCloudMegaEmail,
        controller: _email,
        keyboardType: TextInputType.emailAddress,
        enabled: !_needMfa && !_busy,
      ),
      KField(
        fieldKey: const ValueKey('cloud-mega-password'),
        label: l.sourcesSmbSetupPassword,
        controller: _password,
        focusNode: _passwordFocus,
        secret: true,
        enabled: !_needMfa && !_busy,
      ),
      if (_needMfa)
        KField(
          fieldKey: const ValueKey('cloud-mega-mfa'),
          label: l.sourcesCloudMegaMfa,
          controller: _mfa,
          focusNode: _mfaFocus,
          autofocus: true,
          keyboardType: TextInputType.number,
          help: l.sourcesCloudMegaMfaHelper,
        ),
      _folderField(l),
    ] else
      KField(
        fieldKey: const ValueKey('cloud-mega-link'),
        label: l.sourcesCloudMegaLinkLabel,
        controller: _megaLink,
        keyboardType: TextInputType.url,
        hint: l.sourcesCloudMegaLinkHint,
        help: l.sourcesCloudMegaLinkHelper,
      ),
    _nameField(l),
    FormNote(
      _megaMode == _MegaMode.account
          ? l.sourcesCloudMegaNote
          : l.sourcesCloudMegaLinkNote,
      icon: Icons.lock_outline_rounded,
    ),
  ];

  Widget? _action(AppLocalizations l) {
    if (_editing) {
      return FormAction(
        key: const ValueKey('cloud-save'),
        icon: Icons.check_rounded,
        busy: _busy,
        onPressed: _save,
        label: l.commonSave,
      );
    }
    if (_mega) {
      final link = _megaMode == _MegaMode.link;
      final ready = link
          ? _megaLink.text.trim().isNotEmpty
          : _email.text.trim().isNotEmpty && _password.text.isNotEmpty;
      return FormAction(
        key: const ValueKey('cloud-mega-add'),
        icon: link ? Icons.add_rounded : Icons.login_rounded,
        busy: _busy,
        onPressed: ready ? _addMega : null,
        label: link ? l.sourcesCloudAdd : l.sourcesCloudMegaSignIn,
      );
    }
    final configured =
        (_provider?.configured ?? false) || _clientId.text.trim().isNotEmpty;
    return switch (_step) {
      _Step.start => FormAction(
        key: const ValueKey('cloud-sign-in'),
        icon: Icons.open_in_browser_rounded,
        busy: _busy,
        onPressed: configured ? _signIn : null,
        label: l.sourcesCloudSignIn,
      ),
      _Step.signedIn => FormAction(
        key: const ValueKey('cloud-add'),
        icon: Icons.add_rounded,
        busy: _busy,
        onPressed: _finish,
        label: l.sourcesCloudAdd,
      ),
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final cloud = sourceTypeLabel(l, widget.type);
    return FormWindow(
      title: _editing ? l.sourcesEditTitle : cloud,
      lead: !_editing && !_mega && _step == _Step.start
          ? l.sourcesCloudIntro(cloud)
          : null,
      place: (_step, _megaMode),
      // From the browser or the folder back to the start of the sign-in.
      onBack: !_editing && !_mega && _step != _Step.start
          ? () => setState(() {
              _stop();
              _busy = false;
              _error = null;
              _step = _Step.start;
            })
          : widget.onBack == null
          ? null
          : () {
              _stop();
              widget.onBack!();
            },
      locked: _step == _Step.adding,
      cancelKey: const ValueKey('cloud-cancel'),
      onCancel: () {
        _stop();
        Navigator.pop(context);
      },
      main: _action(l),
      // The page can be lost behind other windows.
      other: !_editing && !_mega && _step == _Step.waiting
          ? KButton(
              key: const ValueKey('cloud-open-again'),
              icon: Icons.open_in_new_rounded,
              onPressed: () {
                final a = _auth;
                if (a != null) unawaited(_open(a));
              },
              label: l.sourcesCloudOpenAgain,
            )
          : null,
      children: [
        if (_editing)
          _nameField(l)
        else if (_mega)
          ..._megaFields(l)
        else
          ..._oauthFields(l, cloud),
        if (_error case final e?)
          FormTrouble(
            child: SourceErrorView(code: e.code, detail: e.detail),
          ),
      ],
    );
  }
}
