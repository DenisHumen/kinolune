// SPDX-License-Identifier: MPL-2.0
//
// Adding a Jellyfin (NET-014) or Emby (NET-015) server: the address (plus
// other addresses tried when it does not answer), then sign-in with a
// password or, on Jellyfin, Quick Connect. Emby has no local code sign-in
// (its codes go through Emby Connect, Emby's cloud): password only.
// Editing changes the name and addresses, or signs the source in again. A
// server found on the network (NET-010) prefills the address and the name.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/discovery.dart';
import '../sources/jellyfin_link.dart';
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import 'add_source_dialog.dart' show SourceErrorView;
import '../widgets/calm_error.dart';
import '../widgets/focusable.dart';
import '../widgets/liquid_tabs.dart';
import '../widgets/form_window.dart';

/// The server address as typed, normalized: `http://` added when no scheme
/// is given, no trailing slash.
AddressResult jellyfinAddress(String text) {
  var a = text.trim();
  if (a.isEmpty) return const AddressResult.fail(SourceFormError.urlEmpty);
  if (!a.contains('://')) a = 'http://$a'; // l10n-ignore
  final uri = Uri.tryParse(a);
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
    return const AddressResult.fail(SourceFormError.urlScheme);
  }
  if (uri.userInfo.isNotEmpty) {
    return const AddressResult.fail(SourceFormError.credentialsInAddress);
  }
  if (uri.host.isEmpty) {
    return const AddressResult.fail(SourceFormError.urlEmpty);
  }
  while (a.endsWith('/')) {
    a = a.substring(0, a.length - 1);
  }
  return AddressResult.ok(a);
}

/// Other addresses, one per line; malformed lines are dropped.
List<String> jellyfinAltAddresses(String text) => [
  for (final line in text.split(RegExp(r'[\n,]')))
    ?jellyfinAddress(line).address,
];

/// How the device is named in the server's dashboard.
String jellyfinDeviceName() {
  final os = Platform.operatingSystem;
  return os.isEmpty ? 'Kinolune' : '${os[0].toUpperCase()}${os.substring(1)}';
}

enum _Mode { password, quickConnect }

/// The add or edit form of a Jellyfin or Emby source ([server]); pops the
/// saved source.
class JellyfinSourceForm extends StatefulWidget {
  const JellyfinSourceForm({
    super.key,
    this.server = SourceType.jellyfin,
    this.initial,
    this.discovered,
    this.onBack,
    this.pollInterval = const Duration(seconds: 2),
  });

  /// [SourceType.jellyfin] or [SourceType.emby].
  final SourceType server;
  final ManagedSource? initial;

  /// A server found on the network (NET-010): its address and name.
  final DiscoveredSource? discovered;
  final VoidCallback? onBack;

  /// How often a Quick Connect code is checked.
  final Duration pollInterval;

  @override
  State<JellyfinSourceForm> createState() => _JellyfinSourceFormState();
}

class _JellyfinSourceFormState extends State<JellyfinSourceForm> {
  final _address = TextEditingController();
  final _alt = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode(debugLabel: 'source-password');
  final _name = TextEditingController();
  _Mode _mode = _Mode.password;
  bool _submitted = false;
  bool _busy = false;
  bool _relinking = false;
  SourceException? _error;
  QuickConnectTicket? _ticket;
  Timer? _poll;
  JellyfinLink? _link;

  bool get _editing => widget.initial != null && !_relinking;

  /// The source that signs in again (BUG-732); null: a new one is added.
  String? get _again => _relinking ? widget.initial?.id : null;

  /// Emby: password sign-in only.
  bool get _emby => widget.server == SourceType.emby;

  @override
  void initState() {
    super.initState();
    final s = widget.initial;
    if (s != null) {
      _address.text = s.address;
      _alt.text = s.altAddresses.join('\n');
      _name.text = s.name;
      _user.text = s.username ?? '';
    } else if (widget.discovered case final d?) {
      // The core builds the address on the IP that answered.
      _address.text = d.url ?? d.host;
      // The id of a container (Docker) is no name; the core gives its own.
      _name.text = RegExp(r'^[0-9a-f]{12}$').hasMatch(d.name) ? '' : d.name;
    }
    _address.addListener(() => setState(() {}));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _link = Services.read(context).jellyfin;
  }

  @override
  void dispose() {
    _cancelQuickConnect();
    _passwordFocus.dispose();
    for (final c in [_address, _alt, _user, _password, _name]) {
      c.dispose();
    }
    super.dispose();
  }

  void _cancelQuickConnect() {
    _poll?.cancel();
    _poll = null;
    final t = _ticket;
    _ticket = null;
    if (t != null) _link?.quickConnectCancel(t.handle);
  }

  List<String> _addresses() => [
    jellyfinAddress(_address.text).address!,
    ...jellyfinAltAddresses(_alt.text),
  ];

  String? get _nameOrNull =>
      _name.text.trim().isEmpty ? null : _name.text.trim();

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

  Future<void> _done(ManagedSource added) async {
    final services = Services.read(context);
    final saved = await services.addedMediaServer(added);
    if (mounted) Navigator.of(context).pop(saved);
  }

  Future<void> _submit() async {
    setState(() {
      _submitted = true;
      _error = null;
    });
    if (jellyfinAddress(_address.text).error != null) return;
    final services = Services.read(context);
    if (_editing) {
      final s = widget.initial!;
      setState(() => _busy = true);
      try {
        final saved = await services.updateSource(
          s.id,
          SourceDraft(
            type: widget.server,
            name: _nameOrNull ?? s.name,
            address: jellyfinAddress(_address.text).address!,
            username: s.username,
            altAddresses: jellyfinAltAddresses(_alt.text),
            scanIntoLibrary: s.scanIntoLibrary,
            autoScan: s.autoScan,
          ),
        );
        if (mounted) Navigator.of(context).pop(saved);
      } catch (e) {
        _fail(e);
      }
      return;
    }
    final link = _link;
    if (link == null) {
      _fail(const SourceException(SourceErrorCode.unsupported));
      return;
    }
    setState(() => _busy = true);
    try {
      switch (_mode) {
        case _Mode.password:
          await _done(
            await link.signIn(
              server: widget.server,
              addresses: _addresses(),
              username: _user.text.trim(),
              password: _password.text,
              deviceName: jellyfinDeviceName(),
              name: _nameOrNull,
              sourceId: _again,
            ),
          );
        case _Mode.quickConnect:
          final ticket = await link.quickConnectStart(
            addresses: _addresses(),
            deviceName: jellyfinDeviceName(),
          );
          if (!mounted) {
            link.quickConnectCancel(ticket.handle);
            return;
          }
          setState(() => _ticket = ticket);
          _poll = Timer.periodic(widget.pollInterval, (_) => _check(link));
      }
    } catch (e) {
      _fail(e);
    }
  }

  bool _checking = false;

  /// The code is approved, the source is being added.
  bool _finishing = false;

  Future<void> _check(JellyfinLink link) async {
    final t = _ticket;
    if (t == null || _checking) return;
    _checking = true;
    try {
      if (!await link.quickConnectPoll(t.handle)) return;
      // Left in the meantime.
      if (_ticket != t) return;
      setState(() => _finishing = true);
      final added = await link.quickConnectFinish(
        t.handle,
        name: _nameOrNull,
        sourceId: _again,
      );
      _poll?.cancel();
      _poll = null;
      _ticket = null;
      await _done(added);
    } catch (e) {
      if (_ticket != null && _ticket != t) return;
      if (_ticket == null && _poll == null && !_busy) return;
      if (mounted) setState(() => _finishing = false);
      // The code can still be approved, or is and waits to be used.
      if (_ticket != null && e is SourceException && e.passes) return;
      _cancelQuickConnect();
      _fail(e);
    } finally {
      _checking = false;
    }
  }

  void _relink() => setState(() {
    _relinking = true;
    _submitted = false;
    _error = null;
  });

  /// The server refused to start Quick Connect: it is switched off there.
  bool _quickConnectOff(SourceException e) =>
      _mode == _Mode.quickConnect &&
      _ticket == null &&
      (e.code == SourceErrorCode.authFailed ||
          e.code == SourceErrorCode.permissionDenied);

  String? _addressError() {
    final e = jellyfinAddress(_address.text).error;
    if (!_submitted || e == null) return null;
    return sourceFormErrorText(context.l10n, e);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final ticket = _ticket;
    final found = widget.discovered != null;
    final others = [
      KField(
        fieldKey: const ValueKey('jellyfin-alt-addresses'),
        label: l.sourcesJellyfinAltAddresses,
        controller: _alt,
        enabled: !_busy,
        keyboardType: TextInputType.url,
        minLines: 1,
        maxLines: 3,
        help: l.sourcesJellyfinAltAddressesHelper,
      ),
      if (!_relinking)
        KField(
          fieldKey: const ValueKey('jellyfin-name'),
          label: l.addSourceDisplayName,
          controller: _name,
          enabled: !_busy,
        ),
    ];
    return FormWindow(
      title: _editing
          ? l.sourcesEditTitle
          : found
          ? widget.discovered!.name
          : sourceTypeLabel(l, widget.server),
      place: ticket == null,
      // From the code back to the answers, which are still there.
      onBack: ticket != null
          ? () => setState(() {
              _cancelQuickConnect();
              _busy = false;
            })
          : widget.onBack == null
          ? null
          : () {
              _cancelQuickConnect();
              widget.onBack!();
            },
      locked: _finishing || _busy && ticket == null,
      onCancel: () {
        _cancelQuickConnect();
        Navigator.pop(context);
      },
      main: ticket != null
          ? null
          : FormAction(
              key: const ValueKey('jellyfin-submit'),
              icon: _editing
                  ? Icons.check_rounded
                  : _mode == _Mode.password
                  ? Icons.login_rounded
                  : Icons.pin_outlined,
              busy: _busy,
              onPressed: _submit,
              label: _editing
                  ? l.commonSave
                  : _mode == _Mode.password
                  ? l.sourcesJellyfinSignIn
                  : l.sourcesJellyfinGetCode,
            ),
      children: [
        if (ticket != null)
          WaitingCode(
            codeKey: const ValueKey('jellyfin-code'),
            code: ticket.code,
            how: l.sourcesJellyfinQuickConnectHow,
            waiting: l.sourcesJellyfinQuickConnectWaiting,
          )
        else ...[
          KField(
            fieldKey: const ValueKey('jellyfin-address'),
            label: l.sourcesFormUrl,
            controller: _address,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            hint: l.sourcesJellyfinAddressHint,
            error: _addressError(),
          ),
          if (_editing) ...[
            ...others,
            if (_link != null) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: KButton(
                  key: const ValueKey('jellyfin-relink'),
                  onPressed: _busy ? null : _relink,
                  icon: Icons.login_rounded,
                  label: l.nextcloudRelink,
                ),
              ),
              const SizedBox(height: 10),
            ],
          ] else ...[
            if (!_emby)
              // The switch of the app, as over the seasons of a show.
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: LiquidTabs(
                      key: const ValueKey('jellyfin-mode'),
                      children: [
                        for (final (mode, label) in [
                          (_Mode.password, l.sourcesJellyfinModePassword),
                          (
                            _Mode.quickConnect,
                            l.sourcesJellyfinModeQuickConnect,
                          ),
                        ])
                          LiquidTab(
                            label: label,
                            selected: _mode == mode,
                            onTap: () {
                              if (_busy) return;
                              setState(() {
                                _mode = mode;
                                _error = null;
                              });
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_mode == _Mode.password) ...[
              KField(
                fieldKey: const ValueKey('jellyfin-user'),
                label: l.nextcloudLogin,
                controller: _user,
                enabled: !_busy,
              ),
              KField(
                fieldKey: const ValueKey('jellyfin-password'),
                label: l.sourcesSmbSetupPassword,
                controller: _password,
                focusNode: _passwordFocus,
                secret: true,
                enabled: !_busy,
                onSubmitted: (_) => _busy ? null : _submit(),
              ),
            ],
          ],
        ],
        if (_error case final e?)
          FormTrouble(
            child: _quickConnectOff(e)
                ? CalmErrorText(
                    l.sourcesJellyfinQuickConnectUnavailable,
                    textKey: const ValueKey('jellyfin-quick-connect-off'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  )
                : _relinking && e.code == SourceErrorCode.invalidSettings
                ? CalmErrorText(
                    l.sourcesRelinkOtherServer,
                    textKey: const ValueKey('jellyfin-other-server'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  )
                : SourceErrorView(code: e.code, detail: e.detail),
          ),
        if (!_editing && ticket == null) ...[
          if (_emby)
            FormNote(
              l.sourcesEmbyLocalUserNote,
              key: const ValueKey('emby-local-user-note'),
              icon: Icons.info_outline_rounded,
              gap: 10,
            ),
          FormNote(
            l.sourcesJellyfinTokenNote,
            icon: Icons.lock_outline_rounded,
            gap: 8,
          ),
          FormMore(
            rowKey: const ValueKey('jellyfin-more'),
            title: l.sourcesMoreServer,
            detail: l.sourcesMoreServerHint,
            children: others,
          ),
        ],
      ],
    );
  }
}
