// SPDX-License-Identifier: MPL-2.0
//
// Setting up the own Kinolune server from the app (SRV-021), in the spirit
// of UniFi: the app finds a server without an owner on the network and
// walks through three steps without a browser —
// 1. the owner: a name, a password and the one-time setup code the server
//    printed when it was installed; this device is connected at once (the
//    server becomes a source, SRV-006);
// 2. folders on the server, browsed through its API (only inside the
//    folders the server allows). A folder may hold anything, mixed: it is
//    added as `video`, the core decides the kind of every file (LIB-025)
//    and the provider splits movies from shows, so the type is not asked
//    (LIB-031); it can still be told per folder as an optional hint;
// 3. the scan, live over the server's event stream (SRV-011), then the
//    library — it fills while the scan runs.
// The same folder picker serves "Settings → Server" (server_manage_screen).
// Phone, desktop and TV (remote): plain focusable widgets, one column.
// The setup code also proves the server (BUG-046): the core sends the code
// and the password only after the server proved the code for the
// certificate the app sees; over plain `http://` nothing can be proved and
// the owner step asks the user to tick that they understand.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../profiles/profile_flows.dart' show ensureSourcesAllowed;
import '../services/app_services.dart';
import '../sources/discovery.dart';
import '../sources/server_admin.dart';
import '../sources/server_notice.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/plain_http_warning.dart';
import 'add_source_dialog.dart' show addFoundKinoluneServer;
import 'server_compat_notice.dart';
import 'server_sync_section.dart' show connectServerSync;
import '../widgets/calm_error.dart';
import '../widgets/closed_folder_help.dart';
import '../sync/device_sync.dart';
import '../widgets/device_art.dart';
import '../widgets/form_window.dart';
import '../widgets/k_panel.dart';
import '../widgets/k_waiting.dart';
import '../widgets/stage_page.dart';
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart';

/// Steps of the setup after the server answered.
enum ServerSetupStep { owner, folders, scan }

/// Opens the setup of [server]. Completes with true when the user went on
/// to the library at the end.
Future<bool> openServerSetup(BuildContext context, DiscoveredServer server) =>
    Navigator.of(context)
        .push<bool>(
          MaterialPageRoute(builder: (_) => ServerSetupScreen(server: server)),
        )
        .then((v) => v ?? false);

/// SRV-023: the setup of new server [id] from a notification, a push or
/// another server's event (`kinolune://setup?server=<id>`). Opens only
/// when this device's LAN announces the server and it still waits to be
/// set up — the address and certificate come from the announcement, never
/// from the link; otherwise nothing happens. True when the user went on to
/// the library at the end.
///
/// SRV-026: the QR code of the server's web page names its [address], too.
/// Such a link also adds a server that is set up already (the sign-in
/// form), by the address when mDNS does not find it: a container behind a
/// bridge is not announced. There the form shows the certificate, as for an
/// address typed by hand.
Future<bool> openNewServer(
  BuildContext context,
  String id, {
  String? address,
  Duration timeout = kServerLookup,
}) async {
  final services = Services.read(context);
  // UI-076: the tap on «Найден новый сервер» may have started the app.
  if (!services.joined) {
    await services.waitJoined();
    if (!context.mounted) return false;
  }
  if (services.serverSetup == null) return false;
  if (address != null && _addedAt(services, address)) {
    _sayAdded(context);
    return true;
  }
  final server = await findNewServerOnLan(
    services.discovery,
    id,
    timeout: address == null ? timeout : kServerLookupWithAddress,
    setUpToo: address != null,
  );
  if (address != null && !(server?.needsSetup ?? false)) {
    if (!context.mounted) return false;
    if (server != null && _added(services, server)) {
      _sayAdded(context);
      return true;
    }
    if (!await ensureSourcesAllowed(context) || !context.mounted) return false;
    final at = Uri.parse('https://$address');
    final added = await addFoundKinoluneServer(
      context,
      server ??
          DiscoveredServer(
            name: 'Kinolune', // l10n-ignore
            host: at.host,
            port: at.port,
            id: id,
          ),
    );
    return added != null;
  }
  if (server == null) {
    debugPrint('New server not found on this LAN');
    return false;
  }
  // BUG-401: a link or a notification is no way around the parent PIN.
  if (!context.mounted ||
      !await ensureSourcesAllowed(context) ||
      !context.mounted) {
    return false;
  }
  unawaited(services.serverNotices?.seen.mark(id));
  return openServerSetup(context, server);
}

bool _addedAt(AppServices services, String address) =>
    services.managedSources.any(
      (m) => m.type == SourceType.kinolune && m.address.endsWith('//$address'),
    );

void _sayAdded(BuildContext context) => ScaffoldMessenger.maybeOf(context)
  ?..hideCurrentSnackBar()
  ..showSnackBar(
    SnackBar(
      key: const ValueKey('server-already-added'),
      content: Text(context.l10n.serverSetupAlreadyAdded),
    ),
  );

/// The words for a failed server call; [owner] and [folders] tell what
/// the user was doing.
String serverErrorText(
  AppLocalizations l,
  Object e, {
  bool owner = false,
  bool folders = false,
}) {
  if (e is! ServerAdminException) return l.serverSetupErrorOther('$e');
  return switch (e.code) {
    ServerErrorCode.forbidden when owner => l.serverSetupErrorCode,
    ServerErrorCode.forbidden when folders => l.serverSetupErrorOutside,
    ServerErrorCode.conflict when owner => l.serverSetupErrorTaken,
    ServerErrorCode.conflict => l.serverSetupErrorFolderTaken,
    ServerErrorCode.invalid when owner => l.serverSetupPasswordShort,
    ServerErrorCode.network => l.serverSetupErrorNetwork,
    ServerErrorCode.untrusted when owner => l.sourcesFirstConnectProofFailed,
    ServerErrorCode.untrusted => l.serverSetupErrorUntrusted,
    ServerErrorCode.locked => l.serverSetupErrorLocked,
    ServerErrorCode.unauthorized => l.serverSetupErrorSignIn,
    ServerErrorCode.incompatible => l.serverSetupErrorUpdate,
    _ => l.serverSetupErrorOther(e.message),
  };
}

/// Why the server could not read a folder: its own words (of its system) in
/// the words of a person, with what to do.
String serverFolderProblem(AppLocalizations l, String raw) {
  final s = raw.toLowerCase();
  bool any(List<String> words) => words.any(s.contains);
  if (any(const [
    'permission denied', // l10n-ignore
    'access is denied',
    'access denied',
    'os error 13',
    'os error 5)',
    'not permitted',
  ])) {
    return l.serverManageFolderDenied;
  }
  if (any(const [
    'no such file',
    'not found',
    'cannot find',
    'os error 2)',
    'os error 3)',
    'does not exist',
  ])) {
    return l.serverManageFolderMissing;
  }
  if (any(const [
    'timed out',
    'timeout',
    'host is down',
    'unreachable',
    'stale file handle',
    'connection reset',
  ])) {
    return l.serverManageFolderSlow;
  }
  return l.serverManageFolderUnread(raw);
}

/// The label of a folder type.
String serverFolderKindLabel(AppLocalizations l, ServerFolderKind k) =>
    switch (k) {
      ServerFolderKind.auto => l.serverSetupKindAuto,
      ServerFolderKind.movies => l.serverSetupKindMovies,
      ServerFolderKind.shows => l.serverSetupKindShows,
      ServerFolderKind.anime => l.serverSetupKindAnime,
      ServerFolderKind.music => l.serverSetupKindMusic,
      ServerFolderKind.personal => l.serverSetupKindPersonal,
    };

IconData serverFolderKindIcon(ServerFolderKind k) => switch (k) {
  ServerFolderKind.auto => Icons.auto_awesome_outlined,
  ServerFolderKind.movies => Icons.movie_outlined,
  ServerFolderKind.shows => Icons.tv_outlined,
  ServerFolderKind.anime => Icons.animation,
  ServerFolderKind.music => Icons.library_music_outlined,
  ServerFolderKind.personal => Icons.folder_special_outlined,
};

/// Asks what folder [name] holds: only when the user wants to tell it
/// (LIB-031); «Разберётся само» is the first answer.
Future<ServerFolderKind?> askServerFolderKind(
  BuildContext context,
  String name,
) => showKForm<ServerFolderKind>(
  context: context,
  maxWidth: 440,
  builder: (context) {
    final l = context.l10n;
    return FormWindow(
      key: const ValueKey('server-kind-dialog'),
      title: l.serverSetupKindTitle(name),
      padded: false,
      children: [
        for (final (i, k) in ServerFolderKind.values.indexed)
          ThingRow(
            key: ValueKey('server-kind-${k.name}'),
            autofocus: i == 0,
            picture: ThingPicture(icon: serverFolderKindIcon(k), size: 40),
            title: serverFolderKindLabel(l, k),
            onTap: () => Navigator.pop(context, k),
          ),
      ],
    );
  },
);

/// A folder the user picked, with its type.
class ChosenFolder {
  const ChosenFolder({required this.folder, required this.kind});

  final ServerFolder folder;
  final ServerFolderKind kind;
}

/// The library name of [c] among [all]: the folder's own name when the
/// app sorts it ([ServerFolderKind.auto]); else the type ("Фильмы"), with
/// the folder name when two folders have the same type.
String chosenLibraryName(
  AppLocalizations l,
  ChosenFolder c,
  List<ChosenFolder> all,
) {
  if (c.kind == ServerFolderKind.auto) {
    // Two chosen folders with the same leaf name (`/a/Video`, `/b/Video`)
    // are told apart by the folder above.
    final same = all.where(
      (o) => o.kind == ServerFolderKind.auto && o.folder.name == c.folder.name,
    );
    return same.length > 1 ? _withParent(c.folder) : c.folder.name;
  }
  final label = serverFolderKindLabel(l, c.kind);
  final same = all.where((o) => o.kind == c.kind).length;
  return same > 1 ? '$label — ${c.folder.name}' : label;
}

/// `Video (a)` for `/media/a/Video`; the bare name at the top.
String _withParent(ServerFolder f) {
  final parts = f.path
      .split(RegExp(r'[/\\]'))
      .where((p) => p.isNotEmpty)
      .toList();
  return parts.length > 1 ? '${f.name} (${parts[parts.length - 2]})' : f.name;
}

/// [name], made unique among [existing] library names: first with the
/// folder above [folder] (or its own name), then with a number.
String uniqueLibraryName(
  String name,
  ServerFolder folder,
  List<String> existing,
) {
  if (!existing.contains(name)) return name;
  final withFolder = name == folder.name
      ? _withParent(folder)
      : '$name — ${folder.name}';
  if (!existing.contains(withFolder)) return withFolder;
  var n = 2;
  while (existing.contains('$withFolder $n')) {
    n++;
  }
  return '$withFolder $n';
}

class ServerSetupScreen extends StatefulWidget {
  const ServerSetupScreen({super.key, required this.server});

  final DiscoveredServer server;

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  ServerProbe? _probe;
  Object? _probeError;
  var _step = ServerSetupStep.owner;
  ServerSession? _session;

  /// Name and password of the owner, to sign this device in as a source
  /// once more if the first try failed. Dropped with the screen.
  String? _owner;
  String? _password;
  String? _sourceId;
  List<ChosenFolder> _chosen = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  ServerSetupLink? get _link => Services.read(context).serverSetup;

  Future<void> _check() async {
    final link = _link;
    if (link == null) {
      setState(
        () => _probeError = const ServerAdminException(
          ServerErrorCode.incompatible,
        ),
      );
      return;
    }
    setState(() {
      _probe = null;
      _probeError = null;
    });
    try {
      final p = await link.probe(
        widget.server.address,
        fingerprint: widget.server.fingerprint,
      );
      if (mounted) setState(() => _probe = p);
    } catch (e) {
      if (mounted) setState(() => _probeError = e);
    }
  }

  /// Step 1 done: the owner exists and this device is signed in.
  Future<void> _ownerCreated(
    ServerSession session,
    String owner,
    String password,
  ) async {
    final services = Services.read(context);
    services.serverSessions.keep(session);
    _owner = owner;
    _password = password;
    await _addSource();
    if (mounted) setState(() => _step = ServerSetupStep.folders);
    unawaited(_connectSync(services.sync, session));
  }

  /// SYNC-023: a new server syncs this device's family from the start. The
  /// server's page offers it again if this fails.
  Future<void> _connectSync(DeviceSync sync, ServerSession session) async {
    if (!sync.available) return;
    try {
      await connectServerSync(sync, session, fingerprint: _probe?.fingerprint);
    } catch (e) {
      debugPrint('server sync not connected yet: $e');
    }
  }

  /// Signs this device in to the server as a source (SRV-006): its library
  /// then shows with the same screens as every other source.
  Future<void> _addSource() async {
    if (_sourceId != null) return;
    final services = Services.read(context);
    final link = services.kinolune;
    final probe = _probe;
    if (link == null || probe == null || _owner == null) return;
    try {
      final saved = await link.signIn(
        address: probe.address,
        fingerprint: probe.fingerprint,
        username: _owner!,
        password: _password!,
        name: widget.server.name,
      );
      await services.addedMediaServer(saved);
      _sourceId = saved.id;
    } catch (e) {
      // Tried again after the scan; the server is set up either way.
      debugPrint('server source not added yet: $e');
    }
  }

  /// The scan is done: the app reads the server's library now.
  Future<void> _scanned() async {
    await _addSource();
    final id = _sourceId;
    if (id != null && mounted) {
      final services = Services.read(context);
      _password = null;
      unawaited(services.scan(sourceId: id));
    }
  }

  void _openLibrary() => Navigator.of(context).pop(true);

  /// This device, the server and the way between them: dark until the
  /// server answers, a whole line of light once this device is let in.
  Widget _art(
    BuildContext context,
    PathState way, {
    bool lit = true,
    bool busy = false,
    IconData? icon,
  }) {
    final d = KDensity.of(context);
    // A phone needs its height for the answers.
    final small = d.isCompact(context);
    final height = d.isTv ? 100.0 : (small ? 80.0 : 112.0);
    return DevicePath(
      maxWidth: small ? 280 : 420,
      from: DeviceArt(kind: thisDeviceKind(context), height: height),
      to: DeviceArt(
        kind: SyncDeviceKind.server,
        height: height,
        lit: lit,
        busy: busy,
        icon: icon,
      ),
      state: way,
    );
  }

  String _stepOf(AppLocalizations l, int i) => l.serverSetupStep(i, 4);

  @override
  Widget build(BuildContext context) =>
      KeyedSubtree(key: const ValueKey('server-setup'), child: _page(context));

  Widget _page(BuildContext context) {
    final l = context.l10n;
    final probe = _probe;
    final server = widget.server;
    if (_probeError case final e?) {
      return StagePage(
        place: 'failed',
        name: l.serverSetupTitle,
        art: _art(context, PathState.broken, lit: false),
        title: server.name,
        main: FormAction(
          key: const ValueKey('server-setup-retry'),
          autofocus: true,
          icon: Icons.refresh_rounded,
          label: l.commonScreenErrorRetry,
          onPressed: _check,
        ),
        children: [
          _ErrorLine(serverErrorText(l, e)),
          // PKG-001: who must update, by the signed releases.json.
          if (e case ServerAdminException(code: ServerErrorCode.incompatible))
            ServerCompatNotice(
              address: server.address,
              fingerprint: server.fingerprint,
            ),
        ],
      );
    }
    if (probe == null) {
      return StagePage(
        place: 'checking',
        name: l.serverSetupTitle,
        art: _art(context, PathState.busy, lit: false, busy: true),
        title: server.name,
        lead: l.serverSetupChecking,
      );
    }
    if (!probe.setupRequired && _session == null) {
      // The server got an owner meanwhile (or was set up elsewhere).
      return StagePage(
        place: 'taken',
        name: l.serverSetupTitle,
        art: _art(context, PathState.idle),
        title: server.name,
        main: FormAction(
          key: const ValueKey('server-setup-add-instead'),
          autofocus: true,
          icon: Icons.login_rounded,
          label: l.serverSetupAddServer,
          onPressed: () async {
            final nav = Navigator.of(context);
            final added = await addFoundKinoluneServer(context, server);
            if (added != null) nav.pop(true);
          },
        ),
        children: [_ErrorLine(l.serverSetupErrorTaken)],
      );
    }
    return switch (_step) {
      ServerSetupStep.owner => _OwnerStep(
        server: server,
        probe: probe,
        art: (busy) => _art(context, busy ? PathState.busy : PathState.idle),
        step: (i) => _stepOf(l, i),
        onCreated: (session, owner, password) {
          _session = session;
          return _ownerCreated(session, owner, password);
        },
      ),
      ServerSetupStep.folders => _FoldersStep(
        session: _session!,
        art: _art(context, PathState.open),
        step: _stepOf(l, 3),
        chosen: _chosen,
        onChanged: (c) => setState(() => _chosen = c),
        onNext: () => setState(() => _step = ServerSetupStep.scan),
      ),
      ServerSetupStep.scan => _ScanStep(
        session: _session!,
        art: (done, failed) => _art(
          context,
          PathState.open,
          busy: !done,
          icon: failed
              ? Icons.priority_high_rounded
              : done
              ? Icons.check_rounded
              : null,
        ),
        step: _stepOf(l, 4),
        chosen: _chosen,
        onScanned: _scanned,
        onOpenLibrary: _openLibrary,
      ),
    };
  }
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => FormTrouble(
    child: CalmErrorText(
      text,
      textKey: const ValueKey('server-setup-error'),
      style: Theme.of(context).textTheme.bodyMedium,
    ),
  );
}

// ------------------------------------------------------------------- owner

typedef _Created = Future<void> Function(
  ServerSession session,
  String owner,
  String password,
);

class _OwnerStep extends StatefulWidget {
  const _OwnerStep({
    required this.server,
    required this.probe,
    required this.art,
    required this.step,
    required this.onCreated,
  });

  final Widget Function(bool busy) art;

  /// «Step i of n».
  final String Function(int i) step;

  final DiscoveredServer server;
  final ServerProbe probe;
  final _Created onCreated;

  @override
  State<_OwnerStep> createState() => _OwnerStepState();
}

class _OwnerStepState extends State<_OwnerStep> {
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  /// What is wrong with the password, said beside it.
  String? _passwordError, _repeatError;

  /// The second question: the code of the server.
  bool _askCode = false;

  /// The user ticked that the password and code go over plain HTTP.
  bool _plainHttpOk = false;

  String? get _fingerprint =>
      widget.probe.fingerprint ?? widget.server.fingerprint;

  /// No certificate: nothing protects or proves anything on the way.
  bool get _plainHttp => _fingerprint == null;

  bool get _blocked => _plainHttp && !_plainHttpOk;

  @override
  void dispose() {
    for (final c in [_name, _password, _repeat, _code]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The first question answered: who the owner is.
  void _next() {
    final l = context.l10n;
    if (_name.text.trim().isEmpty || _blocked) return;
    final short = _password.text.length < 8;
    final differs = _password.text != _repeat.text;
    setState(() {
      _error = null;
      _passwordError = short ? l.serverSetupPasswordShort : null;
      _repeatError = !short && differs ? l.serverSetupPasswordMismatch : null;
      _askCode = !short && !differs;
    });
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    final link = Services.read(context).serverSetup;
    if (link == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await link.setup(
        address: widget.probe.address,
        fingerprint: _fingerprint,
        name: name,
        password: _password.text,
        setupCode: _code.text.trim().isEmpty ? null : _code.text.trim(),
      );
      await widget.onCreated(session, name, _password.text);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = serverErrorText(context.l10n, e, owner: true);
      });
    }
  }

  @override
  Widget build(BuildContext context) =>
      _askCode ? _code2(context) : _who(context);

  Widget _who(BuildContext context) {
    final l = context.l10n;
    return StagePage(
      place: 'owner',
      name: l.serverSetupTitle,
      art: widget.art(false),
      step: widget.step(1),
      stepKey: const ValueKey('server-setup-step'),
      title: l.serverSetupOwnerTitle,
      lead: l.serverSetupOwnerBody,
      main: ListenableBuilder(
        listenable: _name,
        builder: (context, _) => FormAction(
          key: const ValueKey('server-owner-next'),
          icon: Icons.arrow_forward_rounded,
          label: l.newDeviceSendNext,
          onPressed: _blocked || _name.text.trim().isEmpty ? null : _next,
        ),
      ),
      children: [
        _ServerLine(
          name: widget.server.name,
          detail:
              '${l.sourcesKinoluneFound(widget.probe.version)} · '
              '${widget.server.address}',
        ),
        KField(
          fieldKey: const ValueKey('server-owner-name'),
          label: l.serverSetupOwnerName,
          controller: _name,
          autofocus: true,
          textInputAction: TextInputAction.next,
        ),
        KField(
          fieldKey: const ValueKey('server-owner-password'),
          label: l.serverSetupPassword,
          controller: _password,
          secret: true,
          textInputAction: TextInputAction.next,
          help: l.serverSetupPasswordShort,
          error: _passwordError,
        ),
        KField(
          fieldKey: const ValueKey('server-owner-repeat'),
          label: l.serverSetupPasswordRepeat,
          controller: _repeat,
          secret: true,
          textInputAction: TextInputAction.done,
          error: _repeatError,
          gap: 4,
          onSubmitted: (_) => _next(),
        ),
        if (_plainHttp) ...[
          const SizedBox(height: 14),
          PlainHttpWarning(
            key: const ValueKey('server-owner-plain-http'),
            setup: true,
            acknowledged: _plainHttpOk,
            enabled: !_busy,
            onChanged: (v) => setState(() => _plainHttpOk = v),
          ),
        ],
      ],
    );
  }

  Widget _code2(BuildContext context) {
    final l = context.l10n;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) setState(() => _askCode = false);
      },
      child: StagePage(
        place: 'code',
        name: l.serverSetupTitle,
        art: widget.art(_busy),
        step: widget.step(2),
        stepKey: const ValueKey('server-setup-step'),
        title: l.serverSetupCode,
        lead: l.serverSetupCodeHint,
        onBack: _busy ? () {} : () => setState(() => _askCode = false),
        main: FormAction(
          key: const ValueKey('server-owner-submit'),
          icon: Icons.person_add_alt_1_rounded,
          label: l.serverSetupCreateOwner,
          busy: _busy,
          onPressed: _submit,
        ),
        children: [
          KField(
            fieldKey: const ValueKey('server-owner-code'),
            label: l.serverSetupCode,
            hint: 'XXXX-XXXX-XXXX', // l10n-ignore
            controller: _code,
            enabled: !_busy,
            autofocus: true,
            error: _error,
            help: _plainHttp ? null : l.sourcesFirstConnectCodeProves,
            gap: 4,
            onSubmitted: (_) => _busy ? null : _submit(),
          ),
        ],
      ),
    );
  }
}

/// Which server is being set up: a card, on a phone one quiet line.
class _ServerLine extends StatelessWidget {
  const _ServerLine({required this.name, required this.detail});

  final String name;
  final String detail;

  @override
  Widget build(BuildContext context) {
    const key = ValueKey('server-setup-name');
    if (!KDensity.of(context).isCompact(context)) {
      return WorkNotice(
        icon: Icons.dns_rounded,
        text: name,
        textKey: key,
        detail: detail,
        margin: const EdgeInsets.only(bottom: 20),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        children: [
          Text(
            name,
            key: key,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: rowDetailStyle(context),
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------- folders

class _FoldersStep extends StatelessWidget {
  const _FoldersStep({
    required this.session,
    required this.art,
    required this.step,
    required this.chosen,
    required this.onChanged,
    required this.onNext,
  });

  final ServerSession session;
  final Widget art;
  final String step;
  final List<ChosenFolder> chosen;
  final ValueChanged<List<ChosenFolder>> onChanged;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return StagePage(
      place: 'folders',
      name: l.serverSetupTitle,
      art: art,
      step: step,
      stepKey: const ValueKey('server-setup-step'),
      title: l.serverSetupFoldersTitle,
      lead: l.serverSetupFoldersBody,
      main: FormAction(
        key: const ValueKey('server-folders-next'),
        icon: Icons.manage_search_rounded,
        label: l.serverSetupStartScan,
        onPressed: chosen.isEmpty ? null : onNext,
      ),
      children: [
        ServerFolderPicker(
          session: session,
          taken: {for (final c in chosen) c.folder.path},
          // LIB-031: no question; the app sorts what the folder holds.
          onPick: (folder) async => onChanged([
            ...chosen.where((c) => c.folder.path != folder.path),
            ChosenFolder(folder: folder, kind: ServerFolderKind.auto),
          ]),
        ),
        FormOutset(child: RowsHeading(l.serverSetupFoldersChosen)),
        if (chosen.isEmpty)
          Text(
            l.serverSetupFoldersNone,
            key: const ValueKey('server-chosen-none'),
            style: rowDetailStyle(context),
          )
        else
          for (final c in chosen)
            FormOutset(
              child: ThingRow(
                key: ValueKey('server-chosen-${c.folder.path}'),
                picture: ThingPicture(
                  icon: serverFolderKindIcon(c.kind),
                  size: 40,
                ),
                title: chosenLibraryName(l, c, chosen),
                detail: c.folder.path,
                actions: [
                  // LIB-031: the type is an optional hint, never asked.
                  RowButton(
                    key: ValueKey('server-chosen-kind-${c.folder.path}'),
                    icon: Icons.tune_rounded,
                    label: l.serverSetupKindChange,
                    onPressed: () async {
                      final kind = await askServerFolderKind(
                        context,
                        c.folder.name,
                      );
                      if (kind == null) return;
                      onChanged([
                        for (final o in chosen)
                          o.folder.path == c.folder.path
                              ? ChosenFolder(folder: o.folder, kind: kind)
                              : o,
                      ]);
                    },
                  ),
                  RowButton(
                    key: ValueKey('server-chosen-remove-${c.folder.path}'),
                    icon: Icons.close_rounded,
                    label: l.serverSetupFoldersRemove,
                    onPressed: () => onChanged([
                      for (final o in chosen)
                        if (o.folder.path != c.folder.path) o,
                    ]),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/// Browses the folders of the server inside its allowed roots. A folder
/// is opened by a tap; «Добавить эту папку» picks the open one, the plus of
/// a row its folder.
class ServerFolderPicker extends StatefulWidget {
  const ServerFolderPicker({
    super.key,
    required this.session,
    required this.onPick,
    this.taken = const {},
  });

  final ServerSession session;
  final Future<void> Function(ServerFolder folder) onPick;

  /// Paths already picked or in a library: shown as such.
  final Set<String> taken;

  @override
  State<ServerFolderPicker> createState() => _ServerFolderPickerState();
}

class _ServerFolderPickerState extends State<ServerFolderPicker> {
  /// Null: the list of roots.
  ServerFolderListing? _open;
  ServerFolderRoots? _roots;

  /// The folder without rights to read that was tapped, in place of the list.
  ServerFolder? _closed;
  bool _busy = false;
  String? _error;

  /// The focus is somewhere in the picker, or was when a list was replaced.
  final _area = FocusNode(
    debugLabel: 'server-folders',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// Where it goes on after that: «Try again», the row of the folder that was
  /// left, or the first row.
  final _next = FocusNode(debugLabel: 'server-folders-next');
  String? _nextPath;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRoots());
  }

  @override
  void dispose() {
    _area.dispose();
    _next.dispose();
    super.dispose();
  }

  /// What had the focus goes away with the list: a remote and a keyboard go
  /// on inside the picker, at [path] if it is there.
  void _keepFocus([String? path]) {
    if (!_area.hasFocus) return;
    _nextPath = path;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _next.context != null) _next.requestFocus();
    });
  }

  Future<void> _run(Future<void> Function() call) async {
    // The rows are off while the server is asked, and lose the focus.
    final had = _area.hasFocus;
    final from = _closed?.path ?? _open?.path;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await call();
    } catch (e) {
      if (mounted) {
        _error = serverErrorText(context.l10n, e, folders: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (had) {
          _nextPath = from;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _next.context != null) _next.requestFocus();
          });
        }
      }
    }
  }

  Future<void> _loadRoots() => _run(() async {
    final roots = await widget.session.roots();
    if (!mounted) return;
    _roots = roots;
    _open = null;
    _closed = null;
  });

  Future<void> _enter(String path) => _run(() async {
    final listing = await widget.session.folders(path);
    if (!mounted) return;
    _open = listing;
    _closed = null;
  });

  /// Once more after the command: the folder opens, or stays closed.
  Future<void> _again(ServerFolder folder) => _run(() async {
    try {
      final listing = await widget.session.folders(folder.path);
      if (!mounted) return;
      _open = listing;
      _closed = null;
    } on ServerAdminException catch (e) {
      if (e.code != ServerErrorCode.forbidden) rethrow;
    }
  });

  /// `/` is the computer: every folder of it is in reach, itself is not a
  /// folder with films.
  bool _isComputer(String path) => path == '/';

  String _nameOf(String path) {
    final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final open = _open;
    final closed = _closed;
    final List<ServerFolder> folders = closed != null
        ? const []
        : open == null
        ? (_roots?.roots ?? const [])
        : open.folders;
    final next = folders.any((f) => f.path == _nextPath)
        ? _nextPath
        : folders.firstOrNull?.path;
    // Everything on one matte panel: where we are, then what is there.
    return Focus(
      focusNode: _area,
      canRequestFocus: false,
      skipTraversal: true,
      child: _panel(context, l, d, open, closed, folders, next),
    );
  }

  Widget _panel(
    BuildContext context,
    AppLocalizations l,
    KDensity d,
    ServerFolderListing? open,
    ServerFolder? closed,
    List<ServerFolder> folders,
    String? next,
  ) {
    return KPanel(
      borderRadius: BorderRadius.circular(d.panelRadius),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (open != null || closed != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 8, 4),
              child: Row(
                children: [
                  if (closed != null)
                    RowButton(
                      key: const ValueKey('server-folder-up'),
                      icon: Icons.arrow_upward_rounded,
                      label: l.serverSetupFoldersUp,
                      onPressed: _busy
                          ? null
                          : () {
                              _keepFocus(closed.path);
                              setState(() => _closed = null);
                            },
                    )
                  else if (open?.parent case final parent?)
                    RowButton(
                      key: const ValueKey('server-folder-up'),
                      icon: Icons.arrow_upward_rounded,
                      label: l.serverSetupFoldersUp,
                      onPressed: _busy ? null : () => _enter(parent),
                    ),
                  RowButton(
                    key: const ValueKey('server-folder-roots'),
                    icon: Icons.dns_outlined,
                    label: l.serverSetupFoldersRoots,
                    onPressed: _busy ? null : _loadRoots,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      switch (closed?.path ?? open?.path ?? '') {
                        final p when _isComputer(p) => l.serverFolderComputer,
                        final p => p,
                      },
                      key: const ValueKey('server-folder-path'),
                      style: rowDetailStyle(context),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_busy) const KWaiting(size: 24),
                ],
              ),
            )
          else if (_busy)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: KWaiting(size: ThingPicture.heightOf(context)),
              ),
            ),
          if (_error case final e?)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: _ErrorLine(e),
            ),
          if (closed != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClosedFolderHelp(
                    path: closed.path,
                    command: closed.openCommand,
                    disk: closed.closedDisk,
                  ),
                  const SizedBox(height: 10),
                  KButton(
                    key: const ValueKey('server-folder-again'),
                    focusNode: _next,
                    icon: Icons.refresh_rounded,
                    label: l.commonScreenErrorRetry,
                    onPressed: _busy ? null : () => _again(closed),
                  ),
                ],
              ),
            ),
          if (!_busy && closed == null && folders.isEmpty && _error == null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                l.serverSetupFoldersEmpty,
                key: const ValueKey('server-folder-empty'),
                style: rowDetailStyle(context),
              ),
            ),
          for (final f in folders)
            ThingRow(
              key: ValueKey('server-folder-${f.path}'),
              focusNode: f.path == next ? _next : null,
              picture: ThingPicture(
                icon: widget.taken.contains(f.path)
                    ? Icons.check_rounded
                    : f.closed
                    ? Icons.lock_outline_rounded
                    : _isComputer(f.path)
                    ? Icons.dns_outlined
                    : Icons.folder_outlined,
                size: 38,
              ),
              title: _isComputer(f.path) ? l.serverFolderComputer : f.name,
              detail: f.closed
                  ? l.serverFolderClosed
                  : open == null && !_isComputer(f.path)
                  ? f.path
                  : null,
              titleStyle: Theme.of(context).textTheme.titleSmall,
              trailing: const RowChevron(),
              enabled: !_busy,
              onTap: () {
                if (!f.closed) {
                  unawaited(_enter(f.path));
                  return;
                }
                _keepFocus();
                setState(() => _closed = f);
              },
              actions: [
                if (open != null && !f.closed)
                  RowButton(
                    key: ValueKey('server-folder-pick-${f.path}'),
                    icon: Icons.add_rounded,
                    label: '${l.serverSetupFoldersAddThis}: ${f.name}',
                    onPressed: _busy || widget.taken.contains(f.path)
                        ? null
                        : () => widget.onPick(f),
                  ),
              ],
            ),
          // Not here at all: the end of the install command decides.
          if ((_roots?.installCommand, _roots?.limited) case (
            final install?,
            final limited?,
          ) when open == null && closed == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              child: TerminalCommand(
                name: 'server-folder-missing',
                words: limited
                    ? l.serverFolderMissingLimited
                    : l.serverFolderMissing,
                command:
                    '$install --whole-computer'
                    '${limited ? '' : ' --media ${l.serverFolderExample}'}',
              ),
            ),
          if (open != null && closed == null && !_isComputer(open.path))
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: KButton(
                key: const ValueKey('server-folder-add'),
                focusNode: folders.isEmpty ? _next : null,
                expand: true,
                icon: Icons.add_rounded,
                label: l.serverSetupFoldersAddThis,
                onPressed: _busy || widget.taken.contains(open.path)
                    ? null
                    : () => widget.onPick(
                        ServerFolder(name: _nameOf(open.path), path: open.path),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}

// -------------------------------------------------------------------- scan

/// How the scan of one chosen folder goes.
class _FolderScan {
  _FolderScan(this.chosen);

  final ChosenFolder chosen;
  int? libraryId;
  String? error;

  /// The library as the server last told it, for [ServerLibrary.closedFolder].
  ServerLibrary? library;
  int files = 0;
  double progress = 0;
  bool running = false;
  bool done = false;
}

class _ScanStep extends StatefulWidget {
  const _ScanStep({
    required this.session,
    required this.art,
    required this.step,
    required this.chosen,
    required this.onScanned,
    required this.onOpenLibrary,
  });

  final ServerSession session;
  final Widget Function(bool done, bool failed) art;
  final String step;
  final List<ChosenFolder> chosen;
  final Future<void> Function() onScanned;
  final VoidCallback onOpenLibrary;

  @override
  State<_ScanStep> createState() => _ScanStepState();
}

class _ScanStepState extends State<_ScanStep> {
  late final List<_FolderScan> _scans = [
    for (final c in widget.chosen) _FolderScan(c),
  ];
  StreamSubscription<ServerEvent>? _events;
  Timer? _poll;
  bool _finished = false;
  final _open = FocusNode(debugLabel: 'server-setup-open');

  @override
  void initState() {
    super.initState();
    // Listen first: no progress of the new libraries is missed.
    _events = widget.session.events().listen(_onEvent, onError: (Object _) {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_create());
    });
    // The stream is the live view; a slow look at the status catches what
    // a broken connection lost.
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  @override
  void dispose() {
    _events?.cancel();
    _poll?.cancel();
    _open.dispose();
    super.dispose();
  }

  _FolderScan? _of(int? libraryId) =>
      _scans.where((s) => s.libraryId == libraryId).firstOrNull;

  void _onEvent(ServerEvent e) {
    if (!mounted) return;
    switch (e.kind) {
      case ServerEventKind.scan:
        final s = _of(e.libraryId);
        if (s == null || s.done) return;
        setState(() {
          s.running = true;
          s.files = e.filesFound > s.files ? e.filesFound : s.files;
          s.progress = e.progress;
          if (e.error case final raw?) {
            s.error = serverFolderProblem(context.l10n, raw);
          }
        });
      case ServerEventKind.updated:
        final s = _of(e.libraryId);
        if (s != null && s.running) {
          setState(() {
            s.done = true;
            s.running = false;
          });
          _maybeFinished();
        }
        unawaited(_refresh());
      case ServerEventKind.lagged || ServerEventKind.connected:
        unawaited(_refresh());
      case ServerEventKind.disconnected ||
          ServerEventKind.serverFound ||
          ServerEventKind.other:
        break;
    }
  }

  Future<void> _create() async {
    final l = context.l10n;
    for (final s in _scans) {
      try {
        final lib = await widget.session.addLibrary(
          name: chosenLibraryName(l, s.chosen, widget.chosen),
          path: s.chosen.folder.path,
          kind: s.chosen.kind,
        );
        if (!mounted) return;
        setState(() => s.libraryId = lib.id);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          s.error = serverErrorText(l, e, folders: true);
          s.done = true;
        });
      }
    }
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    ServerStatus status;
    try {
      status = await widget.session.status();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    setState(() {
      for (final s in _scans) {
        final lib = status.libraries
            .where((x) => x.id == s.libraryId)
            .firstOrNull;
        if (lib == null) continue;
        if (lib.files > s.files) s.files = lib.files;
        s.library = lib;
        final scanning =
            status.scanRunning &&
            (status.scanningLibrary == null ||
                status.scanningLibrary == lib.id);
        if (lib.lastScanMs != null && !scanning) {
          s.done = true;
          s.running = false;
          if (lib.lastError case final raw?) {
            s.error = serverFolderProblem(context.l10n, raw);
          }
        }
      }
    });
    _maybeFinished();
  }

  void _maybeFinished() {
    if (_finished || _scans.any((s) => !s.done)) return;
    _finished = true;
    _poll?.cancel();
    unawaited(widget.onScanned());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && KDensity.of(context).isTv) _open.requestFocus();
    });
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final bad = _scans.where((s) => s.error != null).length;
    final files = _scans.fold(0, (n, s) => n + s.files);
    // The end has words of its own: what is there now, or that it is not.
    final failed = _finished && bad == _scans.length;
    return StagePage(
      // One place: only its words change, the action keeps its focus.
      place: 'scan',
      name: l.serverSetupTitle,
      art: widget.art(_finished, failed),
      step: widget.step,
      stepKey: const ValueKey('server-setup-step'),
      title: failed
          ? l.serverSetupFailedTitle
          : _finished
          ? l.serverSetupReadyTitle
          : l.serverSetupScanTitle,
      lead: failed
          ? l.serverSetupFailedBody
          : _finished
          ? [
              l.serverSetupScanFiles(files),
              if (bad > 0) l.serverManageStatusFolders(bad),
            ].join('. ')
          : l.serverSetupScanBody,
      main: FormAction(
        key: const ValueKey('server-setup-open-library'),
        focusNode: _open,
        autofocus: true,
        icon: Icons.video_library_outlined,
        label: l.serverSetupOpenLibrary,
        onPressed: widget.onOpenLibrary,
      ),
      children: [
        for (final s in _scans)
          FormOutset(
            child: ThingRow(
              key: ValueKey('server-scan-${s.chosen.folder.path}'),
              picture: ThingPicture(
                icon: s.error != null
                    ? Icons.error_outline_rounded
                    : s.done
                    ? Icons.check_rounded
                    : serverFolderKindIcon(s.chosen.kind),
                tone: s.error == null ? null : KColors.statusProblem,
                progress: s.running && s.progress > 0 ? s.progress : null,
                busy: !s.done,
              ),
              title: chosenLibraryName(l, s.chosen, widget.chosen),
              detail:
                  s.error ??
                  [
                    l.serverSetupScanFiles(s.files),
                    if (s.done)
                      l.serverSetupScanDone
                    else if (!s.running)
                      l.serverSetupScanWaiting,
                  ].join(' · '),
              detailKey: ValueKey('server-scan-files-${s.chosen.folder.path}'),
              detailLines: 5,
              below: switch (s.library) {
                ServerLibrary(
                  :final closedFolder?,
                  :final openCommand,
                  :final closedDisk,
                )
                    when s.done =>
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: ClosedFolderHelp(
                      path: closedFolder,
                      command: openCommand,
                      disk: closedDisk,
                    ),
                  ),
                _ => null,
              },
            ),
          ),
      ],
    );
  }
}

// -------------------------------------------------------- found on the LAN

/// Kinolune servers on the network for the first run (UI-042) and the
/// library: «Найден сервер Kinolune — настроить?» for one without an owner,
/// «Добавить этот сервер» for one that is set up and not added yet.
/// Nothing when the build has no server client or nothing is found.
class FoundKinoluneServers extends StatefulWidget {
  const FoundKinoluneServers({super.key, this.onSetUp});

  /// After a setup that ended in «Открыть медиатеку».
  final VoidCallback? onSetUp;

  @override
  State<FoundKinoluneServers> createState() => _FoundKinoluneServersState();
}

class _FoundKinoluneServersState extends State<FoundKinoluneServers> {
  Stream<List<DiscoveredServer>>? _servers;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    if (services.serverSetup == null || services.kinolune == null) {
      return const SizedBox.shrink();
    }
    final servers = _servers ??= services.discovery.watchServers();
    return StreamBuilder<List<DiscoveredServer>>(
      stream: servers,
      builder: (context, snap) {
        final list = [
          for (final s in snap.data ?? const <DiscoveredServer>[])
            if (s.needsSetup || !_added(services, s)) s,
        ];
        if (list.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final s in list)
              _FoundServerRow(
                key: ValueKey('found-server-${s.id ?? s.address}'),
                server: s,
                onSetUp: widget.onSetUp,
              ),
          ],
        );
      },
    );
  }
}

/// Whether [server] is one of the user's sources already.
bool _added(AppServices services, DiscoveredServer server) =>
    services.managedSources.any(
      (m) =>
          m.type == SourceType.kinolune &&
          (m.address.contains(server.address) ||
              (server.fingerprint != null && m.tlsPin == server.fingerprint)),
    );

class _FoundServerRow extends StatelessWidget {
  const _FoundServerRow({super.key, required this.server, this.onSetUp});

  final DiscoveredServer server;
  final VoidCallback? onSetUp;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final setup = server.needsSetup;
    final id = server.id ?? server.address;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: KPanel(
        borderRadius: BorderRadius.circular(d.panelRadius),
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, box) {
            final text = [
              // It is there and waits: its light is on.
              const DeviceArt(kind: SyncDeviceKind.server, height: 68),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      setup ? l.serverSetupFoundTitle : server.name,
                      style: theme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      setup
                          ? l.serverSetupFoundBody(server.name)
                          : l.serverSetupAddServerBody(server.name),
                      style: rowDetailStyle(context),
                    ),
                  ],
                ),
              ),
            ];
            final action = KButton(
              key: ValueKey(
                setup ? 'found-server-setup-$id' : 'found-server-add-$id',
              ),
              icon: setup ? Icons.auto_awesome_rounded : Icons.add_rounded,
              label: setup ? l.serverSetupFoundAction : l.serverSetupAddServer,
              onPressed: () async {
                if (setup) {
                  final done = await openServerSetup(context, server);
                  if (done) onSetUp?.call();
                } else {
                  await addFoundKinoluneServer(context, server);
                }
              },
            );
            final large = MediaQuery.textScalerOf(context).scale(10) / 10;
            // BUG-155: beside the button a phone had room for two letters.
            return box.maxWidth / large < 480
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: text),
                      const SizedBox(height: 14),
                      action,
                    ],
                  )
                : Row(children: [...text, const SizedBox(width: 12), action]);
          },
        ),
      ),
    );
  }
}

/// The home notice while the app is open: «Найден сервер Kinolune —
/// настроить?» for a server without an owner. «Не сейчас» hides it for
/// this run. The network is watched for two minutes after the home screen
/// opens, then left alone.
class ServerFoundBanner extends StatefulWidget {
  const ServerFoundBanner({
    super.key,
    this.watchFor = const Duration(minutes: 2),
  });

  final Duration watchFor;

  @override
  State<ServerFoundBanner> createState() => _ServerFoundBannerState();
}

class _ServerFoundBannerState extends State<ServerFoundBanner> {
  StreamSubscription<List<DiscoveredServer>>? _sub;
  Timer? _stop;
  List<DiscoveredServer> _found = const [];
  final _marked = <String>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sub != null) return;
    final services = Services.of(context);
    if (services.serverSetup == null || !services.discovery.supported) return;
    _sub = services.discovery.watchServers().listen((list) {
      if (!mounted) return;
      final waiting = [
        for (final s in list)
          if (s.needsSetup) s,
      ];
      // SRV-023: seen here, so the agent or the Android check does not
      // show it again.
      for (final s in waiting) {
        final id = s.id;
        if (id != null && _marked.add(id)) {
          unawaited(services.serverNotices?.seen.mark(id));
        }
      }
      setState(() => _found = waiting);
      // Keep watching while one is shown: it disappears once set up.
      if (waiting.isNotEmpty) _stop?.cancel();
    }, onError: (Object _) {});
    _stop = Timer(widget.watchFor, () {
      if (_found.isEmpty) _sub?.cancel();
    });
  }

  @override
  void dispose() {
    _stop?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final shown = [
      for (final s in _found)
        if (!services.dismissedServerNotices.contains(s.id ?? s.address)) s,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    final server = shown.first;
    final l = context.l10n;
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(d.pageInsets.left, 8, d.pageInsets.right, 8),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: KPanel(
            borderRadius: BorderRadius.circular(d.panelRadius),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: ThingRow(
              key: const ValueKey('home-server-banner'),
              picture: const DeviceArt(kind: SyncDeviceKind.server, height: 48),
              title: l.serverSetupBannerLine(server.name),
              trailing: const RowChevron(),
              onTap: () => openServerSetup(context, server),
              actions: [
                RowButton(
                  key: const ValueKey('home-server-banner-dismiss'),
                  icon: Icons.close_rounded,
                  label: l.serverSetupDismiss,
                  onPressed: () => setState(
                    () => services.dismissedServerNotices.add(
                      server.id ?? server.address,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
