// SPDX-License-Identifier: MPL-2.0
//
// Setting up the own Kinolune server from the app (SRV-021), on one page
// (SRV-029, ADR-0262): the app finds a server without an owner on the
// network, and the person
// 1. enters the one-time code the server printed when it was installed, a
//    name and a password; this device is connected at once (the server
//    becomes a source, SRV-006). The server shows its folders only to its
//    owner, so then the fields fold into one line and
// 2. chooses the folders with the files right there, through the server's
//    API. A folder may hold anything, mixed: it is added as `video`, the
//    core decides the kind of every file (LIB-025), so the type is not
//    asked (LIB-031); it can still be told as an optional hint;
// 3. saves. The scan goes on live in the same place (SRV-011), and the
//    library is open meanwhile. The other devices of the family get the
//    server by themselves.
// Everything about the way to the server is under «Дополнительно»: nobody
// has to choose it. The same folder picker serves «Settings → Server»
// (server_manage_screen). Phone, desktop and TV (remote): plain focusable
// widgets, one column. What went wrong stands beside its field, takes the
// focus, and nothing typed is lost.
// The setup code also proves the server (BUG-046): the core sends the code
// and the password only after the server proved the code for the
// certificate the app sees; over plain `http://` nothing can be proved and
// the page asks the user to tick that they understand.

import 'dart:async';

import 'package:flutter/services.dart'
    show Clipboard, KeyEvent, KeyUpEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../platform/app_menu.dart' show AppMenuModel;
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
import 'server_remote_section.dart' show ServerMore, otherDeviceNames;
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

/// Opens the setup of [server]. Completes with true when the user went on
/// to the library at the end. [code]: the setup code when it is known.
Future<bool> openServerSetup(
  BuildContext context,
  DiscoveredServer server, {
  String? code,
}) => Navigator.of(context)
    .push<bool>(
      MaterialPageRoute(
        builder: (_) => ServerSetupScreen(server: server, code: code),
      ),
    )
    .then(_openedLibrary);

/// «Open the library» was pressed on the last page: the shell shows it,
/// wherever the setup was opened from. The first run has no shell yet and
/// goes on by itself.
bool _openedLibrary(bool? pressed) {
  if (pressed ?? false) AppMenuModel.instance.shell?.openLibrary();
  return pressed ?? false;
}

/// SRV-029: the folders of a server this person owns and has just signed in
/// to, when it has none yet: without them it would look broken. The same
/// page, from its second half. [sourceId]: the server among the sources.
Future<void> openServerFolders(
  BuildContext context,
  DiscoveredServer server, {
  required ServerSession session,
  required String owner,
  required String sourceId,
  required String version,
}) => Navigator.of(context)
    .push<bool>(
      MaterialPageRoute(
        builder: (_) => ServerSetupScreen(
          server: server,
          signedIn: (
            session: session,
            owner: owner,
            sourceId: sourceId,
            version: version,
          ),
        ),
      ),
    )
    .then(_openedLibrary);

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
    ServerErrorCode.network ||
    ServerErrorCode.answerLost => l.serverSetupErrorNetwork,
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

/// The setup code in [text] as the server prints it: out of a whole pasted
/// line, a link with `code=` or letters without dashes. Anything else stays
/// as it is: the server says whether it fits.
String setupCodeIn(String text) {
  final all = Uri.tryParse(text.trim())?.queryParameters['code'] ?? text;
  for (final between in const ['[-\u2010-\u2015]', r'\s', '']) {
    final found = RegExp(
      '(?<![A-Za-z0-9])'
      '[A-Za-z0-9]{4}(?:$between[A-Za-z0-9]{4}){3}'
      '(?![A-Za-z0-9])',
    ).firstMatch(all)?[0];
    if (found == null) continue;
    final letters = found.replaceAll(RegExp('[^A-Za-z0-9]'), '').toUpperCase();
    return [for (var i = 0; i < 16; i += 4) letters.substring(i, i + 4)]
        .join('-');
  }
  return all.trim();
}

/// How the other devices of the person get the server.
enum _Others {
  /// They sign in by themselves.
  letIn,

  /// They ask for the password once.
  password,

  /// The same, because the person wanted it so.
  asked,

  /// There are none this device knows of.
  none,
}

class ServerSetupScreen extends StatefulWidget {
  const ServerSetupScreen({
    super.key,
    required this.server,
    this.code,
    this.signedIn,
  });

  final DiscoveredServer server;

  /// The setup code when it is known already (a QR code, a link).
  final String? code;

  /// The owner is known already ([openServerFolders]): only the folders are
  /// left to choose.
  final ({
    ServerSession session,
    String owner,
    String sourceId,
    String version,
  })?
  signedIn;

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  ServerProbe? _probe;
  Object? _probeError;

  // What is typed lives as long as the page: no error loses it.
  late final _code = TextEditingController(
    text: widget.code == null ? null : setupCodeIn(widget.code!),
  );
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _codeNode = FocusNode(debugLabel: 'server-setup-code');
  final _nameNode = FocusNode(debugLabel: 'server-setup-name');
  final _passwordNode = FocusNode(debugLabel: 'server-setup-password');
  final _open = FocusNode(debugLabel: 'server-setup-open');

  /// What is wrong, said beside its field; [_error] over the action.
  String? _codeError, _nameError, _passwordError, _error;
  bool _busy = false;

  /// The person ticked that the password and code go over plain HTTP.
  bool _plainHttpOk = false;

  /// A TV has no eye in the field.
  bool _letters = false;

  /// The person's other devices are let in without the password.
  bool _family = true;

  /// The last try reached the proven server, its answer did not come: the
  /// owner may be this very person.
  bool _answerLost = false;

  /// The owner exists and this device is signed in.
  ServerSession? _session;
  String _owner = '';
  String? _sourceId;
  _Others? _others;

  List<ChosenFolder> _chosen = const [];

  /// Folders the server did not take, by path.
  Map<String, String> _refused = const {};
  _ServerScan? _scan;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    // What was wrong is gone as soon as the person types.
    for (final c in [_code, _name, _password]) {
      c.addListener(_typed);
    }
    if (widget.signedIn case final known?) {
      _session = known.session;
      _owner = known.owner;
      _sourceId = known.sourceId;
      _probe = ServerProbe(
        address: widget.server.address,
        fingerprint: widget.server.fingerprint,
        version: known.version,
        setupRequired: false,
      );
      return;
    }
    unawaited(_check());
  }

  @override
  void dispose() {
    for (final c in [_code, _name, _password]) {
      c.dispose();
    }
    for (final n in [_codeNode, _nameNode, _passwordNode, _open]) {
      n.dispose();
    }
    _scan?.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final link = Services.read(context).serverSetup;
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

  // ------------------------------------------------------------- the owner

  String? get _fingerprint => _probe?.fingerprint ?? widget.server.fingerprint;

  /// No certificate: nothing protects or proves anything on the way.
  bool get _plainHttp => _fingerprint == null;

  /// What the fields held when they were called wrong.
  var _blamed = (code: '', name: '', password: '');

  /// Takes the error off a field whose text changed. A move of the cursor
  /// comes here too and changes nothing.
  void _typed() {
    final code = _codeError != null && _code.text != _blamed.code;
    final name = _nameError != null && _name.text != _blamed.name;
    final password =
        _passwordError != null && _password.text != _blamed.password;
    if (!mounted || !(code || name || password)) return;
    setState(() {
      if (code) _codeError = null;
      if (name) _nameError = null;
      if (password) _passwordError = null;
    });
  }

  /// Says what is wrong with a field and puts the person there.
  void _wrong({String? code, String? name, String? password}) {
    _blamed = (code: _code.text, name: _name.text, password: _password.text);
    setState(() {
      _codeError = code;
      _nameError = name;
      _passwordError = password;
    });
    final node = code != null
        ? _codeNode
        : name != null
        ? _nameNode
        : _passwordNode;
    // The fields were closed while the server was asked.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) node.requestFocus();
    });
  }

  /// The person is putting it right: what was wrong with the field goes.
  void _typed(VoidCallback clear, String? error) {
    if (error != null) setState(clear);
  }

  Future<void> _continue() async {
    final services = Services.read(context);
    final link = services.serverSetup;
    final probe = _probe;
    if (_busy || link == null || probe == null) return;
    if (_plainHttp && !_plainHttpOk) return;
    final l = context.l10n;
    final name = _name.text.trim();
    final noCode = _code.text.trim().isEmpty;
    final short = _password.text.length < 8;
    if (noCode || name.isEmpty || short) {
      return _wrong(
        code: noCode ? l.serverSetupCodeEmpty : null,
        name: name.isEmpty ? l.serverSetupNameEmpty : null,
        password: short ? l.serverSetupPasswordShort : null,
      );
    }
    setState(() {
      _busy = true;
      _codeError = _nameError = _passwordError = _error = null;
    });
    // Kept here: the person may leave the page while the server answers.
    final password = _password.text;
    try {
      final session = await _own(link, probe, name, password);
      _answerLost = false;
      await _ownerCreated(services, session, name, password);
    } catch (e) {
      _answerLost =
          e is ServerAdminException &&
          (e.code == ServerErrorCode.answerLost ||
              _answerLost && e.code == ServerErrorCode.network);
      if (!mounted) return;
      setState(() => _busy = false);
      final text = serverErrorText(l, e, owner: true);
      switch (e) {
        case ServerAdminException(
          code: ServerErrorCode.forbidden ||
              ServerErrorCode.untrusted ||
              ServerErrorCode.locked,
        ):
          _wrong(code: text);
        case ServerAdminException(code: ServerErrorCode.invalid):
          _wrong(password: text);
        case ServerAdminException(code: ServerErrorCode.conflict):
          // Somebody was faster: the page asks the server again.
          await _check();
          if (mounted && (_probe?.setupRequired ?? false)) {
            setState(() => _error = text);
          }
        case _:
          setState(() => _error = text);
      }
    }
  }

  /// Makes the owner. When the answer to an earlier try was lost, the owner
  /// may exist already: then these very name and password sign in.
  Future<ServerSession> _own(
    ServerSetupLink link,
    ServerProbe probe,
    String name,
    String password,
  ) async {
    try {
      return await link.setup(
        address: probe.address,
        fingerprint: _fingerprint,
        name: name,
        password: password,
        setupCode: setupCodeIn(_code.text),
      );
    } on ServerAdminException catch (e) {
      // Without the code of the server any more: `forbidden` or `conflict`.
      if (!_answerLost ||
          e.code != ServerErrorCode.conflict &&
              e.code != ServerErrorCode.forbidden) {
        rethrow;
      }
      try {
        return await link.signIn(
          address: probe.address,
          fingerprint: _fingerprint,
          name: name,
          password: password,
        );
      } on ServerAdminException catch (_) {
        throw e;
      }
    }
  }

  /// Goes to its end also when the page is gone: the one-time code is used
  /// up, and the server is this person's.
  Future<void> _ownerCreated(
    AppServices services,
    ServerSession session,
    String name,
    String password,
  ) async {
    services.serverSessions.keep(session);
    _owner = name;
    // Leaving now loses nothing: the server is in the list already.
    await _addSource(services, password);
    if (mounted) {
      setState(() {
        _session = session;
        _busy = false;
      });
    }
    unawaited(_tellFamily(services, session));
  }

  /// Signs this device in to the server as a source (SRV-006): its library
  /// then shows with the same screens as every other source. False: it is
  /// not in the list yet.
  Future<bool> _addSource(AppServices services, String password) async {
    if (_sourceId != null) return true;
    final link = services.kinolune;
    final probe = _probe;
    if (link == null || probe == null) return false;
    try {
      final saved = await link.signIn(
        address: probe.address,
        fingerprint: probe.fingerprint,
        username: _owner,
        password: password,
        name: widget.server.name,
      );
      await services.addedMediaServer(saved);
      _sourceId = saved.id;
    } catch (e) {
      // Tried again with the folders; the server is set up either way.
      debugPrint('server source not added yet: $e');
      return false;
    }
    try {
      // SRV-029: «Дополнительно» is on this very page, no line later.
      await services.remoteAccess?.told(_sourceId!);
    } catch (e) {
      debugPrint('Not kept as told: $e');
    }
    return true;
  }

  /// SYNC-023: a new server syncs this device's family from the start, and
  /// SRV-029: lets its devices in without the password. The server's page
  /// offers the sync again if this fails.
  Future<void> _tellFamily(AppServices services, ServerSession session) async {
    final sync = services.sync;
    if (!sync.available) return;
    final family = sync.devices().any(
      (d) => !d.thisDevice && d.kind != SyncDeviceKind.server,
    );
    var letIn = false;
    try {
      await connectServerSync(sync, session, fingerprint: _fingerprint);
      if (_sourceId case final id? when _family) {
        letIn = await services.remoteAccess?.letFamilyIn(id) ?? false;
      }
    } catch (e) {
      debugPrint('server sync not connected yet: $e');
    }
    if (!mounted) return;
    setState(
      () => _others = !family
          ? _Others.none
          : letIn
          ? _Others.letIn
          : !_family
          ? _Others.asked
          : _Others.password,
    );
  }

  // ----------------------------------------------------------- the folders

  void _choose(List<ChosenFolder> chosen) => setState(() {
    _chosen = chosen;
    _refused = {
      for (final MapEntry(:key, :value) in _refused.entries)
        if (chosen.any((c) => c.folder.path == key)) key: value,
    };
    if (_refused.isEmpty) _error = null;
  });

  Future<void> _save() async {
    final session = _session;
    if (_busy || session == null || _chosen.isEmpty) return;
    final l = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
      _refused = const {};
    });
    // Listens first: no progress of the new libraries is missed.
    final scan = _scan ??= _ServerScan(
      session,
      problem: (raw) => serverFolderProblem(context.l10n, raw),
      onFinished: _scanned,
    );
    final services = Services.read(context);
    final hadSource = _sourceId != null;
    final added = await _addSource(services, _password.text);
    if (added && !hadSource) unawaited(_tellFamily(services, session));
    final refused = <String, String>{};
    for (final c in _chosen) {
      if (scan.has(c)) continue;
      try {
        final lib = await session.addLibrary(
          name: chosenLibraryName(l, c, _chosen),
          path: c.folder.path,
          kind: c.kind,
        );
        if (!mounted) return;
        scan.add(c, lib.id);
      } catch (e) {
        final had = await _alreadyThere(session, c, e);
        if (!mounted) return;
        if (had != null) {
          scan.add(c, had);
        } else {
          refused[c.folder.path] = serverErrorText(l, e, folders: true);
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _refused = refused;
      _saved = refused.isEmpty && added;
      _error = refused.isEmpty
          ? (added ? null : l.serverSetupNotConnected)
          : l.serverSetupFoldersFailed(
              [
                for (final c in _chosen)
                  if (refused.containsKey(c.folder.path)) c.folder.name,
              ].join(', '),
            );
    });
    if (!_saved) return;
    scan.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _open.requestFocus();
    });
  }

  /// The answer to an earlier try was lost, the folder is there: its id.
  static Future<int?> _alreadyThere(
    ServerSession session,
    ChosenFolder c,
    Object e,
  ) async {
    if (e is! ServerAdminException || e.code != ServerErrorCode.conflict) {
      return null;
    }
    try {
      return (await session.status()).libraries
          .where((lib) => lib.path == c.folder.path)
          .firstOrNull
          ?.id;
    } catch (_) {
      return null;
    }
  }

  /// The scan is done: the app reads the server's library now.
  Future<void> _scanned() async {
    if (!mounted) return;
    setState(() {});
    final id = _sourceId;
    if (id != null) unawaited(Services.read(context).scan(sourceId: id));
  }

  // -------------------------------------------------------------- the page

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
            // What was typed is not typed again.
            String? typed(String s) => s.trim().isEmpty ? null : s;
            final added = await addFoundKinoluneServer(
              context,
              server,
              username: typed(_name.text),
              password: typed(_password.text),
            );
            if (added != null) nav.pop(true);
          },
        ),
        children: [_ErrorLine(l.serverSetupErrorTaken)],
      );
    }
    final session = _session;
    return StagePage(
      // One place to the end: nothing turns over (SRV-029).
      place: 'setup',
      name: l.serverSetupTitle,
      art: _art(
        context,
        session != null
            ? PathState.open
            : _busy
            ? PathState.busy
            : PathState.idle,
        icon: _saved ? Icons.check_rounded : null,
      ),
      title: _saved ? l.serverSetupAdded : server.name,
      lead: _saved
          ? switch (_scan) {
              final scan? when scan.finished => l.serverSetupScanFiles(
                scan.files,
              ),
              _ => l.serverSetupScanBody,
            }
          : '${l.sourcesKinoluneFound(probe.version)} · ${server.address}',
      main: _action(l),
      children: [
        if (session == null)
          ..._ownerFields(context)
        else ...[
          Semantics(
            liveRegion: true,
            child: FormNote(
              l.serverSetupYours(_owner),
              key: const ValueKey('server-setup-yours'),
              icon: Icons.check_circle_outline_rounded,
            ),
          ),
          if (_saved) ..._savedRows(l) else ..._folderFields(context, session),
        ],
        if (_error case final e?) ...[
          const SizedBox(height: 12),
          _ErrorLine(e, key: ValueKey(e)),
        ],
        if (_more(context) case final more?) ...[
          const SizedBox(height: 20),
          more,
        ],
      ],
    );
  }

  /// The one white action: what comes next on this page.
  Widget _action(AppLocalizations l) {
    if (_saved) {
      return FormAction(
        key: const ValueKey('server-setup-open-library'),
        focusNode: _open,
        icon: Icons.video_library_outlined,
        label: l.serverSetupOpenLibrary,
        onPressed: () => Navigator.of(context).pop(true),
      );
    }
    if (_session != null) {
      return FormAction(
        key: const ValueKey('server-folders-save'),
        icon: _error == null ? Icons.check_rounded : Icons.refresh_rounded,
        label: _error == null ? l.commonSave : l.commonScreenErrorRetry,
        busy: _busy,
        onPressed: _chosen.isEmpty ? null : _save,
      );
    }
    return FormAction(
      key: const ValueKey('server-owner-submit'),
      icon: Icons.arrow_forward_rounded,
      label: l.serverSetupContinue,
      busy: _busy,
      onPressed: _plainHttp && !_plainHttpOk ? null : _continue,
    );
  }

  /// The settings of the way to the server, closed; there is nothing to set
  /// before the server is this person's.
  Widget? _more(BuildContext context) {
    final link = Services.of(context).remoteAccess;
    final id = _sourceId;
    if (_session == null || link == null || id == null) return null;
    return ServerMore(link: link, sourceId: id);
  }

  List<Widget> _ownerFields(BuildContext context) {
    final l = context.l10n;
    final tv = KDensity.of(context).isTv;
    return [
      Text(
        l.serverSetupIntro,
        key: const ValueKey('server-setup-intro'),
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: KColors.textSecondary),
      ),
      const SizedBox(height: 18),
      KField(
        fieldKey: const ValueKey('server-owner-code'),
        label: l.serverSetupCode,
        hint: 'XXXX-XXXX-XXXX-XXXX', // l10n-ignore
        controller: _code,
        focusNode: _codeNode,
        enabled: !_busy,
        autofocus: true,
        textInputAction: TextInputAction.next,
        error: _codeError,
        onChanged: (_) => _typed(() => _codeError = null, _codeError),
        help: l.serverSetupCodeHint,
        trailing: tv
            ? null
            : RowButton(
                key: const ValueKey('server-owner-code-paste'),
                icon: Icons.content_paste_rounded,
                label: l.menuPaste,
                onPressed: _busy ? null : _paste,
              ),
      ),
      KField(
        fieldKey: const ValueKey('server-owner-name'),
        label: l.serverSetupOwnerName,
        controller: _name,
        focusNode: _nameNode,
        enabled: !_busy,
        textInputAction: TextInputAction.next,
        error: _nameError,
        onChanged: (_) => _typed(() => _nameError = null, _nameError),
      ),
      KField(
        fieldKey: const ValueKey('server-owner-password'),
        label: l.serverSetupPassword,
        controller: _password,
        focusNode: _passwordNode,
        enabled: !_busy,
        secret: !(tv && _letters),
        textInputAction: TextInputAction.done,
        help: l.serverSetupPasswordShort,
        error: _passwordError,
        onChanged: (_) => _typed(() => _passwordError = null, _passwordError),
        gap: 4,
        onSubmitted: (_) => unawaited(_continue()),
      ),
      if (tv)
        FormSwitch(
          key: const ValueKey('server-owner-password-show'),
          title: l.serverSetupShowPassword,
          value: _letters,
          onChanged: (on) => setState(() => _letters = on),
        ),
      // Who else gets in, before it happens (SRV-029).
      if (otherDeviceNames(Services.of(context).sync) case final names
          when names.isNotEmpty)
        FormSwitch(
          key: const ValueKey('server-owner-family'),
          title: l.serverFamilyTitle,
          detail: l.serverFamilyDetailNames(names),
          value: _family,
          onChanged: _busy ? null : (on) => setState(() => _family = on),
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
    ];
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted || text == null || text.trim().isEmpty) return;
    setState(() {
      _code.text = setupCodeIn(text);
      _codeError = null;
    });
    // The code is there: the next question.
    _nameNode.requestFocus();
  }

  List<Widget> _folderFields(BuildContext context, ServerSession session) {
    final l = context.l10n;
    final picker = ServerFolderPicker(
      session: session,
      taken: {for (final c in _chosen) c.folder.path},
      // LIB-031: no question; the app sorts what the folder holds.
      onPick: (folder) async => _choose([
        ..._chosen.where((c) => c.folder.path != folder.path),
        ChosenFolder(folder: folder, kind: ServerFolderKind.auto),
      ]),
    );
    return [
      FormOutset(child: RowsHeading(l.serverSetupFoldersTitle)),
      IgnorePointer(
        ignoring: _busy,
        child: KDensity.of(context).isTv ? _RemoteStays(child: picker) : picker,
      ),
      FormOutset(child: RowsHeading(l.serverSetupFoldersChosen)),
      if (_chosen.isEmpty)
        Text(
          l.serverSetupFoldersNone,
          key: const ValueKey('server-chosen-none'),
          style: rowDetailStyle(context),
        )
      else
        for (final c in _chosen) FormOutset(child: _chosenRow(l, c)),
    ];
  }

  Widget _chosenRow(AppLocalizations l, ChosenFolder c) {
    final path = c.folder.path;
    final refused = _refused[path];
    final there = _scan?.has(c) ?? false;
    return ThingRow(
      key: ValueKey('server-chosen-$path'),
      picture: ThingPicture(
        icon: refused != null
            ? Icons.error_outline_rounded
            : there
            ? Icons.check_rounded
            : serverFolderKindIcon(c.kind),
        tone: refused == null ? null : KColors.statusProblem,
        size: 40,
      ),
      title: chosenLibraryName(l, c, _chosen),
      detail: refused ?? path,
      detailLines: refused == null ? 1 : 4,
      actions: [
        if (!there) ...[
          // LIB-031: the type is an optional hint, never asked.
          RowButton(
            key: ValueKey('server-chosen-kind-$path'),
            icon: Icons.tune_rounded,
            label: l.serverSetupKindChange,
            onPressed: _busy ? null : () => _tellKind(c),
          ),
          RowButton(
            key: ValueKey('server-chosen-remove-$path'),
            icon: Icons.close_rounded,
            label: l.serverSetupFoldersRemove,
            onPressed: _busy
                ? null
                : () => _choose([
                    for (final o in _chosen)
                      if (o.folder.path != path) o,
                  ]),
          ),
        ],
      ],
    );
  }

  Future<void> _tellKind(ChosenFolder c) async {
    final kind = await askServerFolderKind(context, c.folder.name);
    if (kind == null || !mounted) return;
    _choose([
      for (final o in _chosen)
        o.folder.path == c.folder.path
            ? ChosenFolder(folder: o.folder, kind: kind)
            : o,
    ]);
  }

  List<Widget> _savedRows(AppLocalizations l) => [
    if (_others case final others?)
      Semantics(
        liveRegion: true,
        child: FormNote(
          switch (others) {
            _Others.letIn => l.serverSetupAddedDevices(
              otherDeviceNames(Services.of(context).sync),
            ),
            _Others.password || _Others.asked => l.serverSetupAddedPassword,
            _Others.none => l.serverSetupAddedAlone,
          },
          key: const ValueKey('server-setup-others'),
          icon: Icons.devices_rounded,
        ),
      ),
    if (_scan case final scan?)
      ListenableBuilder(
        listenable: scan,
        builder: (context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in scan.folders) FormOutset(child: _scanRow(l, s)),
          ],
        ),
      ),
  ];

  Widget _scanRow(AppLocalizations l, _FolderScan s) {
    final path = s.chosen.folder.path;
    return ThingRow(
      key: ValueKey('server-scan-$path'),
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
      title: chosenLibraryName(l, s.chosen, _chosen),
      detail:
          s.error ??
          [
            l.serverSetupScanFiles(s.files),
            if (s.done)
              l.serverSetupScanDone
            else if (!s.running)
              l.serverSetupScanWaiting,
          ].join(' · '),
      detailKey: ValueKey('server-scan-files-$path'),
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
    );
  }
}

/// Keeps the remote of a TV among the folders of [child] (SRV-029). They
/// are read from the server at every step, and nothing can be focused
/// meanwhile: without this the light would jump to the action of the page.
/// Leaving with an arrow is leaving.
class _RemoteStays extends StatefulWidget {
  const _RemoteStays({required this.child});

  final Widget child;

  @override
  State<_RemoteStays> createState() => _RemoteStaysState();
}

class _RemoteStaysState extends State<_RemoteStays> {
  final _node = FocusNode(
    debugLabel: 'server-folders',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// The row the remote was on.
  Key? _row;

  /// An arrow was pressed just now: what moves is the person.
  bool _arrow = false;
  Timer? _look;
  int _looks = 0;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_moved);
    // The first folders are on their way.
    _comeBack();
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_moved);
    _look?.cancel();
    _node.dispose();
    super.dispose();
  }

  /// The focus is somewhere else. The node of this widget is not told when
  /// the row that had it is gone, so the manager is asked.
  void _moved() {
    final now = FocusManager.instance.primaryFocus;
    final inside = now != null && now.ancestors.contains(_node);
    if (inside) {
      _look?.cancel();
      _row = _rowOf(now) ?? _row;
    } else if (_inside && !_arrow) {
      _comeBack();
    }
    _inside = inside;
  }

  bool _inside = false;

  static Key? _rowOf(FocusNode? node) =>
      node?.context?.findAncestorWidgetOfExactType<ThingRow>()?.key;

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyUpEvent &&
        {
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.arrowLeft,
          LogicalKeyboardKey.arrowRight,
        }.contains(event.logicalKey)) {
      _arrow = true;
      WidgetsBinding.instance
        ..addPostFrameCallback((_) => _arrow = false)
        ..scheduleFrame();
    }
    return KeyEventResult.ignored;
  }

  /// Looks for a folder to stand on until the server has answered.
  void _comeBack() {
    _looks = 0;
    _look?.cancel();
    _look = Timer.periodic(const Duration(milliseconds: 50), (t) {
      if (!mounted || ++_looks > 100) return t.cancel();
      final all = [
        for (final n in _node.traversalDescendants)
          if (n.canRequestFocus && n is! FocusScopeNode) n,
      ];
      if (all.isEmpty) return;
      final rows = all.where((n) => _rowOf(n) != null);
      t.cancel();
      (rows.where((n) => _rowOf(n) == _row).firstOrNull ??
              rows.firstOrNull ??
              all.first)
          .requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) =>
      Focus(focusNode: _node, onKeyEvent: _onKey, child: widget.child);
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => FormTrouble(
    child: Semantics(
      liveRegion: true,
      child: CalmErrorText(
        text,
        textKey: const ValueKey('server-setup-error'),
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    ),
  );
}

// ----------------------------------------------------------------- folders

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
          if ((_roots?.installCommand, _roots?.limited)
              case (final install?, final limited?)
              when open == null && closed == null)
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

/// How the scan of one saved folder goes.
class _FolderScan {
  _FolderScan(this.chosen, this.libraryId);

  final ChosenFolder chosen;
  final int libraryId;
  String? error;

  /// The library as the server last told it, for [ServerLibrary.closedFolder].
  ServerLibrary? library;
  int files = 0;
  double progress = 0;
  bool running = false;
  bool done = false;
}

/// Follows the scan of the folders the page saved: live over the event
/// stream of the server (SRV-011); a slow look at its status catches what a
/// broken connection lost.
class _ServerScan extends ChangeNotifier {
  _ServerScan(this.session, {required this.problem, required this.onFinished}) {
    _events = session.events().listen(_onEvent, onError: (Object _) {});
  }

  final ServerSession session;

  /// The words for what the server says about a folder.
  final String Function(String raw) problem;

  /// Every folder is read, or cannot be; once.
  final Future<void> Function() onFinished;

  final folders = <_FolderScan>[];
  StreamSubscription<ServerEvent>? _events;
  Timer? _poll;
  bool _finished = false;
  bool _disposed = false;

  bool get finished => _finished;

  /// In all folders together.
  int get files => folders.fold(0, (n, s) => n + s.files);

  bool has(ChosenFolder c) =>
      folders.any((s) => s.chosen.folder.path == c.folder.path);

  void add(ChosenFolder c, int libraryId) {
    folders.add(_FolderScan(c, libraryId));
    notifyListeners();
  }

  /// All folders are there.
  void start() {
    _poll ??= Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_refresh()),
    );
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _disposed = true;
    _events?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  void _onEvent(ServerEvent e) {
    if (_disposed) return;
    final s = folders.where((s) => s.libraryId == e.libraryId).firstOrNull;
    switch (e.kind) {
      case ServerEventKind.scan:
        if (s == null || s.done) return;
        s
          ..running = true
          ..files = e.filesFound > s.files ? e.filesFound : s.files
          ..progress = e.progress;
        if (e.error case final raw?) s.error = problem(raw);
        notifyListeners();
      case ServerEventKind.updated:
        if (s != null && s.running) {
          s
            ..done = true
            ..running = false;
          notifyListeners();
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

  Future<void> _refresh() async {
    if (folders.isEmpty) return;
    final ServerStatus status;
    try {
      status = await session.status();
    } catch (_) {
      return;
    }
    if (_disposed) return;
    for (final s in folders) {
      final lib = status.libraries
          .where((x) => x.id == s.libraryId)
          .firstOrNull;
      if (lib == null) continue;
      if (lib.files > s.files) s.files = lib.files;
      s.library = lib;
      final scanning =
          status.scanRunning &&
          (status.scanningLibrary == null || status.scanningLibrary == lib.id);
      if (lib.lastScanMs != null && !scanning) {
        s
          ..done = true
          ..running = false;
        if (lib.lastError case final raw?) s.error = problem(raw);
      }
    }
    notifyListeners();
    _maybeFinished();
  }

  void _maybeFinished() {
    // Not while folders are still being saved.
    if (_finished || _poll == null || folders.any((s) => !s.done)) return;
    _finished = true;
    _poll?.cancel();
    unawaited(onFinished());
  }
}

// -------------------------------------------------------- found on the LAN

/// Kinolune servers on the network for the first run (UI-042) and the
/// library: «Найден сервер Kinolune — настроить?» for one without an owner,
/// «Добавить этот сервер» for one that is set up and not added yet.
/// Nothing when the build has no server client or nothing is found.
class FoundKinoluneServers extends StatefulWidget {
  const FoundKinoluneServers({super.key, this.onSetUp, this.none});

  /// Shown while there is none.
  final Widget? none;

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
      return widget.none ?? const SizedBox.shrink();
    }
    final servers = _servers ??= services.discovery.watchServers();
    return StreamBuilder<List<DiscoveredServer>>(
      stream: servers,
      builder: (context, snap) {
        final list = [
          for (final s in snap.data ?? const <DiscoveredServer>[])
            if (s.needsSetup || !_added(services, s)) s,
        ];
        if (list.isEmpty) return widget.none ?? const SizedBox.shrink();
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
