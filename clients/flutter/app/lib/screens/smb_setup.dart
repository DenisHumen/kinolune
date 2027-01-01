// SPDX-License-Identifier: MPL-2.0
//
// Adding a network folder (SMB) without knowing what a share is (UI-028):
// 1. the server — found on the network or any address the user pastes;
// 2. sign in — user and password, or guest, checked right away;
// 3. the folder — the server's shared folders, then folders inside them,
//    and a big "Use this folder" button.
// A path typed in step 1 (`/home/alex/films`, `\\nas\home\alex\films`) is
// looked up on the server by the core (`smb_find`), so the user never has
// to know the share name. The same folder browser fixes an existing source
// ("Choose folder" in the edit form and on a broken source).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../library/library_queries.dart' show compareNames;
import '../services/app_services.dart';
import '../sources/discovery.dart';
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../errors/error_view.dart' show ErrorDetails;
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/k_waiting.dart';
import '../widgets/shift_guard.dart';
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart' show WorkWaiting;

/// A plain sentence with the next step for an error of the SMB setup.
String sourcesSmbErrorText(
  AppLocalizations l,
  SourceErrorCode code, {
  bool guest = false,
}) => switch (code) {
  SourceErrorCode.unreachable ||
  SourceErrorCode.timedOut => l.sourcesSmbErrorUnreachable,
  SourceErrorCode.authFailed when guest => l.sourcesSmbErrorGuestRefused,
  SourceErrorCode.permissionDenied when guest => l.sourcesSmbErrorGuestRefused,
  SourceErrorCode.authFailed => l.sourcesSmbErrorAuth,
  SourceErrorCode.shareNotFound => l.sourcesErrorShareNotFound,
  SourceErrorCode.pathNotFound ||
  SourceErrorCode.notADirectory => l.sourcesSmbErrorFolderNotFound,
  SourceErrorCode.permissionDenied => l.sourcesSmbErrorPermission,
  _ => sourceErrorText(l, code),
};

/// "nas › Media › Movies".
String smbPlaceLabel(String server, SmbPlace? place) => [
  server,
  if (place != null) place.share,
  if (place != null) ...place.folder.split('/').where((s) => s.isNotEmpty),
].join(' › ');

/// "share" or "share / folder" for the user.
String smbFoundText(AppLocalizations l, SmbPlace p) => p.folder.isEmpty
    ? l.sourcesSmbSetupFoundShare(p.share)
    : l.sourcesSmbSetupFoundOne(p.share, p.folder);

/// What went wrong, in one sentence, and what the server really said
/// under «Details» (UI-029).
class _ErrorBox extends StatelessWidget {
  const _ErrorBox(this.text, {this.detail = ''});

  final String text;

  /// The core's technical message (secrets masked).
  final String detail;

  @override
  Widget build(BuildContext context) => FormTrouble(
    child: Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('smb-error'),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
        decoration: BoxDecoration(
          color: KColors.statusProblem.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(
            KDensity.of(context).controlRadius,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 20,
                  color: KColors.statusProblem,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    text,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
              ],
            ),
            if (detail.isNotEmpty)
              KeyedSubtree(
                key: const ValueKey('smb-error-details'),
                child: ErrorDetails(details: detail),
              ),
          ],
        ),
      ),
    ),
  );
}

/// Domain, SMB version, encryption and signing: collapsed under
/// "Advanced"; the defaults work for almost every server.
class SmbAdvancedFields extends StatelessWidget {
  const SmbAdvancedFields({
    super.key,
    required this.domain,
    required this.settings,
    required this.onChanged,
  });

  final TextEditingController domain;
  final SmbSettings settings;
  final ValueChanged<SmbSettings> onChanged;

  SmbSettings _with({String? version, String? encryption, bool? signing}) =>
      SmbSettings(
        domain: settings.domain,
        version: version ?? settings.version,
        encryption: encryption ?? settings.encryption,
        signingRequired: signing ?? settings.signingRequired,
      );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KField(
          fieldKey: const ValueKey('source-domain'),
          label: l.sourcesFormDomain,
          controller: domain,
        ),
        FormChoices<String>(
          label: l.sourcesFormSmbVersion,
          options: {
            'any': l.sourcesFormSmbVersionAny, // l10n-ignore
            'smb2': l.sourcesFormSmbVersionSmb2, // l10n-ignore
            'smb3': l.sourcesFormSmbVersionSmb3, // l10n-ignore
          },
          value: settings.version,
          onChanged: (v) => onChanged(_with(version: v)),
        ),
        FormChoices<String>(
          label: l.sourcesFormEncryption,
          options: {
            'auto': l.sourcesFormEncryptionAuto, // l10n-ignore
            'required': l.sourcesFormEncryptionRequired, // l10n-ignore
            'off': l.sourcesFormEncryptionOff, // l10n-ignore
          },
          value: settings.encryption,
          onChanged: (v) => onChanged(_with(encryption: v)),
          gap: 8,
        ),
        FormSwitch(
          title: l.sourcesFormSigning,
          value: settings.signingRequired,
          onChanged: (v) => onChanged(_with(signing: v)),
        ),
      ],
    );
  }
}

enum _Step { server, login, folder }

/// The step-by-step SMB add flow. Pops the created [ManagedSource].
class SmbSetupFlow extends StatefulWidget {
  const SmbSetupFlow({super.key, this.discovered, this.onBack});

  /// A server picked on the network before the flow opened.
  final DiscoveredSource? discovered;
  final VoidCallback? onBack;

  @override
  State<SmbSetupFlow> createState() => _SmbSetupFlowState();
}

class _SmbSetupFlowState extends State<SmbSetupFlow> {
  final _server = TextEditingController();
  final _path = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode(debugLabel: 'source-password');
  final _domain = TextEditingController();
  SmbSettings _smb = const SmbSettings();

  /// LAN discovery while step 1 is shown: one stream per visit of the step
  /// (single-subscription; see [_goToLogin]).
  Stream<List<DiscoveredSource>>? _found;

  _Step _step = _Step.server;
  bool _guest = false;
  bool _busy = false;
  bool _serverMissing = false;
  SourceException? _error;

  /// Step 1 has waited for answers long enough to say that nobody did.
  bool _quiet = false;
  Timer? _patience;

  /// Server as parsed in step 1.
  String _host = '';

  /// The server picked in «В этой сети»: its IP and its stable name
  /// (BUG-004), saved with the source while [_host] is that IP.
  ({String host, String name})? _picked;

  /// The name that server had in «В этой сети» (BUG-301).
  ({String host, String name})? _shown;

  /// How the later steps call the server: the name it was found by, or the
  /// address that was typed.
  String get _hostLabel =>
      _shown?.host == _host && _shown!.name.isNotEmpty ? _shown!.name : _host;

  /// Share and folder typed in step 1, for `smbFind`.
  String _typedShare = '';
  String _typedFolder = '';
  List<SmbShareInfo>? _shares;

  /// The login worked but the server does not show its shares (UI-031).
  bool _sharesHidden = false;

  @override
  void initState() {
    super.initState();
    final d = widget.discovered;
    if (d != null) {
      _server.text = splitSmb(d.url ?? '')?.host ?? d.host;
      _host = _server.text;
      _pick(d, _host);
      _step = _Step.login;
    } else {
      _wait();
    }
  }

  /// The search goes on for as long as the step is open; its ring does not.
  void _wait() {
    _quiet = false;
    _patience?.cancel();
    _patience = Timer(kSearchPatience, () {
      if (mounted) setState(() => _quiet = true);
    });
  }

  void _toServer() => setState(() {
    _error = null;
    _step = _Step.server;
    _wait();
  });

  void _pick(DiscoveredSource d, String host) {
    final name = d.stableName;
    _picked = name == null || name.isEmpty ? null : (host: host, name: name);
    _shown = (host: host, name: d.name.trim());
  }

  @override
  void dispose() {
    _patience?.cancel();
    _firstFound.dispose();
    _passwordFocus.dispose();
    for (final c in [_server, _path, _user, _password, _domain]) {
      c.dispose();
    }
    super.dispose();
  }

  SmbLogin get _login => SmbLogin(
    server: _host,
    username: _guest ? '' : _user.text.trim(),
    password: _guest ? '' : _password.text,
    smb: SmbSettings(
      domain: _domain.text.trim().isEmpty ? null : _domain.text.trim(),
      version: _smb.version,
      encryption: _smb.encryption,
      signingRequired: _smb.signingRequired,
    ),
  );

  void _goToLogin([String? host]) {
    final typed = parseSmbInput(host ?? _server.text);
    final path = parseSmbInput(
      _path.text.trim().isEmpty ? '' : '/${_path.text.trim()}',
    );
    if (typed.host.isEmpty) {
      setState(() => _serverMissing = true);
      return;
    }
    final full = typed.path.isNotEmpty ? typed : path;
    _patience?.cancel();
    setState(() {
      // Leaving step 1 cancels its listener; the discovery stream cannot be
      // listened to twice, so "Back" must get a fresh one (UI-029: reusing
      // it threw in build and the dialog turned into a grey box).
      _found = null;
      _serverMissing = false;
      _error = null;
      _host = typed.host;
      _typedShare = full.share;
      _typedFolder = full.folder;
      if (typed.user != null && _user.text.isEmpty) _user.text = typed.user!;
      _step = _Step.login;
    });
  }

  Future<void> _connect() async {
    final manager = Services.read(context).sourceManager;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final shares = await manager.smbShares(_login);
      if (!mounted) return;
      setState(() {
        _shares = shares;
        _sharesHidden = false;
        _busy = false;
        _step = _Step.folder;
      });
    } on SourceException catch (e) {
      if (!mounted) return;
      // The login worked but the server hides its shares (UI-031): the
      // folder step tries the typed path and the usual names, and asks
      // for the share name.
      if (e.code == SourceErrorCode.shareListRefused) {
        setState(() {
          _shares = const [];
          _sharesHidden = true;
          _busy = false;
          _step = _Step.folder;
        });
        return;
      }
      // A server that does not list its shares to this user may still open
      // the folder that was typed: let the folder step try it.
      if (e.code == SourceErrorCode.permissionDenied &&
          _typedShare.isNotEmpty &&
          !_guest) {
        setState(() {
          _shares = const [];
          _busy = false;
          _step = _Step.folder;
        });
        return;
      }
      setState(() {
        _busy = false;
        _error = e;
      });
      if (e.code == SourceErrorCode.authFailed) {
        selectRefusedPassword(context, _password, _passwordFocus);
      }
    }
  }

  Future<void> _create(SmbPlace place) async {
    final services = Services.read(context);
    final login = _login;
    final folder = place.folder;
    final name = folder.isEmpty
        ? place.share
        : folder.split('/').where((s) => s.isNotEmpty).last;
    final draft = SourceDraft(
      type: SourceType.smb,
      name: name,
      address: 'smb://$_host/${place.share}${folder.isEmpty ? '' : '/$folder'}', // l10n-ignore
      username: login.guest ? null : login.username,
      password: login.guest ? null : login.password,
      smb: login.smb,
      // BUG-793: as the other forms do, it follows the user.
      sync: SourceSyncMode.password,
      lanName: _picked?.host == _host ? _picked?.name : null,
    );
    final saved = await services.createSource(draft);
    if (mounted) Navigator.of(context).pop(saved);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final (index, heading) = switch (_step) {
      _Step.server => (1, l.sourcesSmbSetupServerHeading),
      _Step.login => (2, l.sourcesSmbSetupLoginHeading(_hostLabel)),
      _Step.folder => (3, l.sourcesSmbSetupFolderHeading),
    };
    final back = switch (_step) {
      _Step.server => widget.onBack,
      _Step.login =>
        widget.discovered != null && widget.onBack != null
            ? widget.onBack
            : _toServer,
      _Step.folder => () => setState(() => _step = _Step.login),
    };
    final step = l.sourcesSmbSetupStep(index, 3);
    const stepKey = ValueKey('smb-step');
    if (_step == _Step.folder) {
      return SmbFolderBrowser(
        key: const ValueKey('smb-browser'),
        title: heading,
        step: step,
        stepKey: stepKey,
        onBack: back,
        login: _login,
        serverLabel: _hostLabel,
        shares: _shares,
        sharesHidden: _sharesHidden,
        hintShare: _typedShare,
        hintFolder: _typedFolder,
        onPick: _create,
      );
    }
    final server = _step == _Step.server;
    return FormWindow(
      title: heading,
      step: step,
      stepKey: stepKey,
      onBack: back,
      locked: _busy,
      place: _step,
      main: server
          ? FormAction(
              key: const ValueKey('smb-next'),
              icon: Icons.arrow_forward_rounded,
              label: l.sourcesSmbSetupNext,
              onPressed: _goToLogin,
            )
          : FormAction(
              key: const ValueKey('smb-connect'),
              icon: Icons.login_rounded,
              busy: _busy,
              label: _busy
                  ? l.sourcesSmbSetupConnecting
                  : l.sourcesSmbSetupConnect,
              onPressed: _connect,
            ),
      children: server ? _serverStep(l) : _loginStep(l),
    );
  }

  List<Widget> _serverStep(AppLocalizations l) {
    final services = Services.read(context);
    final discovery = services.discovery;
    final tv = KDensity.of(context).isTv;
    final found = discovery.supported ? (_found ??= discovery.watch()) : null;
    return [
      if (found != null)
        StreamBuilder<List<DiscoveredSource>>(
          stream: found,
          builder: (context, snap) => _foundServers(l, snap),
        ),
      KField(
        fieldKey: const ValueKey('smb-server'),
        label: l.sourcesSmbSetupServerField,
        controller: _server,
        // The remote stands on something while nobody has answered yet.
        autofocus: tv,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        hint: l.sourcesSmbSetupServerHint,
        // On a TV the row with the advice may be under the edge: it is said
        // at the field itself.
        help: _alone && tv
            ? l.sourcesSmbSetupNotListed
            : l.sourcesSmbSetupServerHelper,
        error: _serverMissing ? l.sourcesSmbSetupServerEmpty : null,
        onSubmitted: (_) => _goToLogin(),
      ),
      KField(
        fieldKey: const ValueKey('smb-path'),
        label: l.sourcesSmbSetupPathField,
        controller: _path,
        hint: l.sourcesSmbSetupPathHint,
        help: l.sourcesSmbSetupPathHelper,
        onSubmitted: (_) => _goToLogin(),
      ),
      FormMore(
        rowKey: const ValueKey('smb-discovery-help'),
        title: l.sourcesSmbSetupWhereIp,
        // Nobody answered: the advice is needed now.
        open: _alone && !tv,
        children: [
          FormNote(l.sourcesSmbSetupNotListed, gap: 8),
          // Windows asks to allow the app through the firewall on the first
          // search; a "no" or a dismissed prompt hides every answer.
          if (found != null && defaultTargetPlatform == TargetPlatform.windows)
            FormNote(l.sourcesSmbSetupWindowsFirewall, gap: 8),
        ],
      ),
    ];
  }

  /// Nobody answered, or the search does not work here.
  bool get _alone => _quiet && !_met;

  /// The first server that answered: on a TV the remote goes to it, unless an
  /// address is being typed.
  final _firstFound = FocusNode(debugLabel: 'smb-server-first');
  bool _met = false;

  void _meet() {
    if (_met) return;
    _met = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !KDensity.of(context).isTv) return;
      if (_firstFound.context == null || _server.text.isNotEmpty) return;
      _firstFound.requestFocus();
    });
  }

  Widget _foundServers(
    AppLocalizations l,
    AsyncSnapshot<List<DiscoveredSource>> snap,
  ) {
    final servers = <String, DiscoveredSource>{};
    for (final d in snap.data ?? const <DiscoveredSource>[]) {
      if (d.type != SourceType.smb) continue;
      servers.putIfAbsent(splitSmb(d.url ?? '')?.host ?? d.host, () => d);
    }
    if (servers.isEmpty) {
      _met = false;
    } else {
      _meet();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: ShiftGuard(
        revision: servers.length,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (servers.isEmpty)
              Row(
                key: const ValueKey('smb-discovery-empty'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Sockets refused (no network, firewall) or nobody there:
                  // say so instead of "searching" for ever (UI-029).
                  if (snap.hasError || _quiet)
                    Icon(
                      snap.hasError
                          ? Icons.wifi_off_rounded
                          : Icons.search_off_rounded,
                      size: 20,
                      color: KColors.textSecondary,
                    )
                  else
                    const KWaiting(size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        snap.hasError
                            ? l.sourcesSmbSetupDiscoveryFailed
                            : _quiet
                            ? l.sourcesSmbSetupNobody
                            : l.sourcesSmbSetupSearching,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  ),
                ],
              )
            else
              Text(
                l.sourcesSmbSetupFound,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            for (final (i, MapEntry(key: host, value: d))
                in servers.entries.indexed)
              FormOutset(
                child: ThingRow(
                  key: ValueKey('smb-server-$host'),
                  focusNode: i == 0 ? _firstFound : null,
                  picture: const ThingPicture(
                    sign: SourceTypeIcon(SourceType.smb),
                  ),
                  title: d.name,
                  detail: host,
                  trailing: const RowChevron(),
                  onTap: () {
                    _server.text = host;
                    _pick(d, host);
                    _goToLogin(host);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _loginStep(AppLocalizations l) {
    final error = _error;
    return [
      FormSwitch(
        key: const ValueKey('smb-guest'),
        value: _guest,
        title: l.sourcesSmbSetupGuest,
        detail: l.sourcesSmbSetupGuestHint,
        onChanged: _busy ? null : (v) => setState(() => _guest = v),
      ),
      const SizedBox(height: 12),
      if (!_guest) ...[
        KField(
          fieldKey: const ValueKey('smb-user'),
          label: l.sourcesSmbSetupUser,
          controller: _user,
          autofocus: true,
          enabled: !_busy,
          textInputAction: TextInputAction.next,
          help: l.sourcesSmbSetupUserHint,
        ),
        KField(
          fieldKey: const ValueKey('smb-password'),
          label: l.sourcesSmbSetupPassword,
          controller: _password,
          focusNode: _passwordFocus,
          secret: true,
          enabled: !_busy,
          onSubmitted: (_) => _connect(),
        ),
      ],
      if (error != null)
        _ErrorBox(
          sourcesSmbErrorText(l, error.code, guest: _guest),
          detail: sourceErrorDetail(error.detail) ?? '',
        ),
      FormMore(
        rowKey: const ValueKey('smb-advanced'),
        title: l.sourcesFormAdvanced,
        detail: l.sourcesMoreSmb,
        children: [
          SmbAdvancedFields(
            domain: _domain,
            settings: _smb,
            onChanged: (s) => setState(() => _smb = s),
          ),
        ],
      ),
    ];
  }
}

/// The server's shared folders, then the folders inside them, with "Use
/// this folder". With a hint (a path the user typed) it first asks the core
/// where that path is and opens there.
class SmbFolderBrowser extends StatefulWidget {
  const SmbFolderBrowser({
    super.key,
    required this.title,
    required this.login,
    required this.onPick,
    this.step,
    this.stepKey,
    this.onBack,
    this.shares,
    this.sharesHidden = false,
    this.hintShare = '',
    this.hintFolder = '',
    this.actionLabel,
    this.serverLabel,
  });

  /// The server's name over the folders; its address by default.
  final String? serverLabel;

  final String title;
  final String? step;
  final Key? stepKey;
  final VoidCallback? onBack;
  final SmbLogin login;

  /// The share list if already loaded (the add flow loads it to check the
  /// logon).
  final List<SmbShareInfo>? shares;

  /// The add flow already knows that the server hides its share list
  /// (UI-031): ask for the share name.
  final bool sharesHidden;
  final String hintShare;
  final String hintFolder;

  /// Called with the chosen folder; errors it throws are shown.
  final Future<void> Function(SmbPlace place) onPick;

  /// Label of the main button; "Use this folder" by default.
  final String? actionLabel;

  @override
  State<SmbFolderBrowser> createState() => _SmbFolderBrowserState();
}

class _SmbFolderBrowserState extends State<SmbFolderBrowser> {
  /// Null: the list of shares.
  SmbPlace? _at;
  List<SmbShareInfo> _shares = const [];
  List<SourceFolderEntry> _entries = const [];
  List<SmbPlace> _candidates = const [];
  String? _note;
  bool _noteIsWarning = false;
  bool _loading = true;
  bool _saving = false;
  SourceException? _error;

  /// The server hides its share list (UI-031): the share name is typed.
  bool _hidden = false;
  final _shareName = TextEditingController();

  /// Why the typed share [_triedShare] did not open.
  SourceException? _shareNameError;
  String _triedShare = '';

  SourceManager get _manager => Services.read(context).sourceManager;

  @override
  void initState() {
    super.initState();
    _hidden = widget.sharesHidden;
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _shareName.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final l = context.l10n;
    if (!_hidden) {
      try {
        _shares = widget.shares ?? await _manager.smbShares(widget.login);
      } on SourceException catch (e) {
        if (e.code == SourceErrorCode.shareListRefused) {
          _hidden = true;
          _shares = const [];
        } else if (widget.hintShare.isEmpty ||
            e.code != SourceErrorCode.permissionDenied) {
          // Listing may be refused while the typed folder still opens.
          if (mounted) setState(() => _fail(e));
          return;
        }
      }
    }
    final hint = [
      widget.hintShare,
      widget.hintFolder,
    ].where((s) => s.isNotEmpty).join('/');
    // A hidden share list: the core also tries the usual share names.
    if (hint.isNotEmpty || _hidden) {
      try {
        final found = await _manager.smbFind(
          widget.login,
          widget.hintShare,
          widget.hintFolder,
        );
        if (!mounted) return;
        if (found.length == 1 && hint.isNotEmpty) {
          _note = smbFoundText(l, found.first);
          await _open(found.first);
          return;
        }
        if (_hidden) {
          setState(() {
            _candidates = found;
            _note = found.isEmpty
                ? l.sourcesSmbSetupSharesHidden
                : l.sourcesSmbSetupSharesHiddenFound;
            _noteIsWarning = true;
          });
        } else if (found.length > 1) {
          setState(() {
            _candidates = found;
            _note = l.sourcesSmbSetupFoundMany;
          });
        } else {
          setState(() {
            _note = l.sourcesSmbSetupNotFound(hint);
            _noteIsWarning = true;
          });
        }
      } on SourceException catch (e) {
        if (mounted) setState(() => _fail(e));
        return;
      }
    }
    await _open(null);
  }

  void _fail(SourceException e) {
    _loading = false;
    _error = e;
  }

  /// Opens the share typed by the user (UI-031). `name`, `name/folder`
  /// and a pasted `\\server\name\folder` or `smb://server/name` all work.
  void _openTyped() {
    var text = _shareName.text.trim();
    final withServer = RegExp(r'^(\\\\|//|smb://)', caseSensitive: false);
    final pasted = withServer.hasMatch(text);
    text = text.replaceFirst(withServer, '');
    final parts = text
        .split(RegExp(r'[/\\]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (pasted && parts.isNotEmpty) parts.removeAt(0);
    if (parts.isEmpty || _loading) return;
    _triedShare = parts.first;
    unawaited(
      _open(SmbPlace(parts.first, parts.skip(1).join('/')), typed: true),
    );
  }

  /// The latest [_open]: one that was left behind changes nothing.
  int _turn = 0;

  Future<void> _open(SmbPlace? place, {bool typed = false}) async {
    final turn = ++_turn;
    setState(() {
      _loading = true;
      _error = null;
      _shareNameError = null;
    });
    try {
      final entries = place == null
          ? const <SourceFolderEntry>[]
          : await _manager.smbListFolder(
              widget.login,
              place.share,
              place.folder,
            );
      if (!mounted || turn != _turn) return;
      final folders =
          [
            // Kinolune's own folders (trash, sync journal) are not for media.
            for (final e in entries)
              if (!(e.isFolder && e.name.startsWith('.kinolune'))) e,
          ]..sort((a, b) {
            if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
            return compareNames(a.name, b.name);
          });
      setState(() {
        if (typed) _note = null;
        _at = place;
        _entries = folders;
        _loading = false;
      });
    } on SourceException catch (e) {
      if (!mounted || turn != _turn) return;
      setState(() {
        if (typed) {
          // Stay at the name field and say what is wrong with the name.
          _loading = false;
          _shareNameError = e;
        } else {
          _fail(e);
        }
      });
    }
  }

  void _up() {
    final at = _at;
    if (at == null) return;
    final parts = at.folder.split('/').where((s) => s.isNotEmpty).toList();
    _note = null;
    if (parts.isEmpty) {
      unawaited(_open(null));
    } else {
      unawaited(
        _open(SmbPlace(at.share, parts.sublist(0, parts.length - 1).join('/'))),
      );
    }
  }

  Future<void> _pick() async {
    final at = _at;
    if (at == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onPick(at);
    } on SourceException catch (e) {
      if (!mounted) return;
      setState(() {
        // BUG-510: nothing failed, another folder is to be picked: the
        // folders stay in sight.
        if (e.code == SourceErrorCode.alreadyAdded ||
            e.code == SourceErrorCode.holdsAdded) {
          _note = sourceErrorText(context.l10n, e.code);
          _noteIsWarning = true;
        } else {
          _error = e;
        }
      });
    } catch (e) {
      // Never leave the button spinning (CORE-007): show any failure.
      if (mounted) {
        setState(() => _error = SourceException(SourceErrorCode.other, '$e'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// The share name, typed (UI-031): the server does not show its shares.
  Widget _shareNameField(AppLocalizations l) {
    final error = _shareNameError;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KField(
            fieldKey: const ValueKey('smb-share-name'),
            label: l.sourcesSmbSetupShareNameField,
            controller: _shareName,
            autofocus: _candidates.isEmpty,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _openTyped(),
            help: l.sourcesSmbSetupShareNameHint,
            error: error == null
                ? null
                : error.code == SourceErrorCode.shareNotFound
                ? l.sourcesSmbSetupShareNameMissing(_triedShare)
                : sourcesSmbErrorText(l, error.code, guest: widget.login.guest),
            gap: 10,
          ),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: KButton(
              key: const ValueKey('smb-share-open'),
              onPressed: _loading ? null : _openTyped,
              label: l.sourcesSmbSetupShareNameOpen,
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  /// Where this is: the server and the folders, and one up.
  Widget _placeLine(AppLocalizations l) {
    final at = _at;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 12, 6),
      child: Row(
        children: [
          RowButton(
            key: const ValueKey('smb-up'),
            label: l.sourcesSmbSetupUp,
            onPressed: at == null || _loading ? null : _up,
            icon: Icons.arrow_upward_rounded,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              smbPlaceLabel(widget.serverLabel ?? widget.login.server, at),
              key: const ValueKey('smb-location'),
              style: Theme.of(context).textTheme.titleSmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final at = _at;
    final error = _error;
    final note = _note;
    final folders = _entries.where((e) => e.isFolder).toList();
    final files = _entries.length - folders.length;
    Widget quiet(String text, {Key? key}) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Text(text, key: key, style: rowDetailStyle(context)),
    );
    return FormWindow(
      title: widget.title,
      step: widget.step,
      stepKey: widget.stepKey,
      onBack: widget.onBack,
      onUp: at == null ? null : _up,
      locked: _saving,
      place: at,
      padded: false,
      // A folder first: among the shared folders there is nothing to take.
      main: at == null
          ? null
          : FormAction(
              key: const ValueKey('smb-use-folder'),
              icon: Icons.check_rounded,
              busy: _saving,
              onPressed: _loading ? null : _pick,
              label: widget.actionLabel ?? l.sourcesSmbSetupUseFolder,
            ),
      children: [
        _placeLine(l),
        if (note != null)
          Padding(
            key: const ValueKey('smb-note'),
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 0),
            child: FormNote(
              note,
              icon: _noteIsWarning
                  ? Icons.info_outline_rounded
                  : Icons.check_circle_outline_rounded,
              gap: 8,
            ),
          ),
        for (final c in _candidates)
          ThingRow(
            key: ValueKey('smb-candidate-$c'),
            autofocus: c == _candidates.first,
            picture: const ThingPicture(icon: Icons.place_outlined),
            title: smbFoundText(l, c),
            trailing: const RowChevron(),
            onTap: () {
              setState(() {
                _candidates = const [];
                _note = smbFoundText(l, c);
                _noteIsWarning = false;
              });
              unawaited(_open(c));
            },
          ),
        if (at == null && _hidden) _shareNameField(l),
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _ErrorBox(
                  sourcesSmbErrorText(l, error.code, guest: widget.login.guest),
                ),
                KButton(
                  onPressed: () {
                    if (at != null) return unawaited(_open(at));
                    setState(() {
                      _error = null;
                      _loading = true;
                    });
                    unawaited(_start());
                  },
                  icon: Icons.refresh_rounded,
                  label: l.sourcesSmbSetupRetry,
                ),
              ],
            ),
          )
        else if (_loading)
          const WorkWaiting(rows: 4)
        else ...[
          if (at == null && _shares.isEmpty && !_hidden)
            quiet(l.sourcesSmbSetupNoShares),
          if (at == null && _shares.isNotEmpty)
            quiet(l.sourcesSmbSetupSharesHint),
          if (at == null)
            for (final (i, s) in _shares.indexed)
              ThingRow(
                key: ValueKey('smb-share-${s.name}'),
                autofocus: i == 0 && _candidates.isEmpty,
                picture: const ThingPicture(icon: Icons.folder_shared_outlined),
                title: s.name,
                detail: s.comment,
                trailing: const RowChevron(),
                onTap: () {
                  _note = null;
                  unawaited(_open(SmbPlace(s.name)));
                },
              )
          else
            for (final (i, f) in folders.indexed)
              ThingRow(
                key: ValueKey('smb-folder-${f.name}'),
                autofocus: i == 0,
                picture: const ThingPicture(icon: Icons.folder_outlined),
                title: f.name,
                trailing: const RowChevron(),
                onTap: () {
                  _note = null;
                  unawaited(_open(SmbPlace(at.share, f.relPath)));
                },
              ),
          if (at != null && folders.isEmpty && files == 0)
            quiet(l.sourcesSmbSetupEmptyFolder),
          if (at != null && files > 0)
            quiet(
              l.sourcesSmbSetupFiles(files),
              key: const ValueKey('smb-files'),
            ),
        ],
      ],
    );
  }
}

/// Opens the folder browser in a window of its own ("Choose folder" in the
/// edit form and on a broken source). Returns the chosen place, or null.
Future<SmbPlace?> showSmbFolderPicker(
  BuildContext context, {
  required SmbLogin login,
  String hintShare = '',
  String hintFolder = '',
}) => showKForm<SmbPlace>(
  context: context,
  builder: (c) => SmbFolderBrowser(
    title: c.l10n.sourcesSmbSetupFolderHeading,
    login: login,
    hintShare: hintShare,
    hintFolder: hintFolder,
    onPick: (p) async => Navigator.pop(c, p),
  ),
);
