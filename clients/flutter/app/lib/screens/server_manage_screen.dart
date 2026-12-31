// SPDX-License-Identifier: MPL-2.0
//
// «Настройки → Сервер» (SRV-021): the user's own Kinolune servers, and for
// each the owner's view — the folders on the server with their file
// counts, add a folder (the same picker as the setup), remove one, rescan
// one or all, and what the server does now (live over its event stream).
// Managing needs the owner's password once per run of the app; the setup
// hands its session over, so right after it no second sign-in is asked.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../flavor.dart';
import '../l10n/l10n.dart';
import '../platform/notice_agent.dart';
import '../services/app_services.dart';
import '../sources/server_admin.dart';
import '../sources/source_manager.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_tiles.dart';
import 'server_anidb_section.dart';
import 'server_machine_section.dart';
import 'server_os_section.dart';
import 'server_compat_notice.dart';
import 'server_family_screen.dart';
import 'server_owner_session.dart';
import 'server_remote_section.dart';
import 'server_setup_screen.dart';
import 'server_sync_section.dart';
import 'server_trash_section.dart';
import 'server_twitch_section.dart';
import '../widgets/calm_error.dart';
import '../widgets/closed_folder_help.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../widgets/device_art.dart';
import '../widgets/form_window.dart';
import '../widgets/stage_page.dart';
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart';
import '../widgets/k_overlays.dart' show globalBoxOf;
import '../widgets/long_press_menu.dart';

/// The «Сервер» section of the settings: one row per own server.
class ServerSettingsSection extends StatelessWidget {
  const ServerSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final servers = [
      for (final s in services.managedSources)
        if (s.type == SourceType.kinolune) s,
    ];
    return SettingsSection(
      key: const ValueKey('settings-section-server'),
      icon: Icons.dns_outlined,
      title: l.settingsServerTitle,
      subtitle: servers.isEmpty ? null : l.settingsServerSubtitle,
      children: [
        for (final s in servers)
          SettingsTile(
            key: ValueKey('settings-server-${s.id}'),
            icon: Icons.dns_outlined,
            title: s.name,
            subtitle: s.address,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ServerManageScreen(source: s),
              ),
            ),
          ),
        // SRV-025: one library of all the user's servers.
        if (services.serverFamily != null && servers.length >= 2)
          SettingsTile(
            key: const ValueKey('settings-server-family'),
            icon: Icons.merge_type,
            title: l.settingsServerFamily,
            subtitle: l.settingsServerFamilySubtitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const ServerFamilyScreen(),
              ),
            ),
          ),
        // Servers on the network that wait for a setup or are not added.
        FoundKinoluneServers(
          none: servers.isNotEmpty
              ? null
              : Padding(
                  // In the column of the rows' titles.
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Text(
                    l.settingsServerNone,
                    key: const ValueKey('settings-server-none'),
                    // The same size as the other notes in the section cards.
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
        ),
        // SRV-023: tell about new servers while the app is closed.
        if (services.serverNotices case final notices?
            when notices.backgroundSupported)
          NewServerNoticeSwitch(notices: notices),
      ],
    );
  }
}

/// «Сообщать о новых серверах в сети» (SRV-023): the desktop agent or the
/// Android LAN check; on by default.
class NewServerNoticeSwitch extends StatefulWidget {
  const NewServerNoticeSwitch({super.key, required this.notices});

  final ServerNotices notices;

  @override
  State<NewServerNoticeSwitch> createState() => _NewServerNoticeSwitchState();
}

class _NewServerNoticeSwitchState extends State<NewServerNoticeSwitch> {
  bool _on = true;

  @override
  void initState() {
    super.initState();
    widget.notices.enabled().then((on) {
      if (mounted) setState(() => _on = on);
    });
  }

  Future<void> _turn(bool on) async {
    setState(() => _on = on);
    try {
      await widget.notices.setEnabled(on);
    } on Object catch (e) {
      debugPrint('New server notices not switched: $e');
      final was = await widget.notices.enabled();
      if (!mounted) return;
      setState(() => _on = was);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(context.l10n.detailActionFailed)),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsSwitchTile(
      key: const ValueKey('settings-server-notice'),
      icon: Icons.notifications_outlined,
      title: l.serverManageNoticeSwitch,
      subtitle: l.serverManageNoticeSwitchSubtitle,
      value: _on,
      onChanged: (on) => unawaited(_turn(on)),
    );
  }
}

class ServerManageScreen extends StatefulWidget {
  const ServerManageScreen({
    super.key,
    required this.source,
    this.more = false,
  });

  /// The server as a source of this device (SRV-006).
  final ManagedSource source;

  /// «Дополнительно» is open: the person came to change it (SRV-029).
  final bool more;

  @override
  State<ServerManageScreen> createState() => _ServerManageScreenState();
}

class _ServerManageScreenState extends State<ServerManageScreen> {
  ServerSession? _session;
  ServerStatus? _status;
  StreamSubscription<ServerEvent>? _events;
  ServerEvent? _scan;
  String? _error;
  bool _busy = false;

  /// A rescan was asked for just now. A small library is read in a tenth of a
  /// second: without this the button would look dead.
  Timer? _asked;

  bool get _scanning =>
      (_status?.scanRunning ?? false) || (_asked?.isActive ?? false);

  /// The last question about its state got no answer.
  bool _away = false;

  /// Bumped on every reload: «Аккаунт AniDB» asks again (UI-064).
  int _revision = 0;

  /// SRV-023: new servers this server saw on the LAN (id → name).
  final _newServers = <String, String>{};

  final _user = TextEditingController();
  final _password = TextEditingController();

  @override
  void initState() {
    super.initState();
    _user.text = widget.source.username ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final services = Services.read(context);
      final kept = services.serverSessions.of(
        serverSessionAddress(widget.source.address),
      );
      if (kept != null) _start(kept);
    });
  }

  @override
  void dispose() {
    _events?.cancel();
    _asked?.cancel();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  void _start(ServerSession session) {
    setState(() => _session = session);
    _events = session.events().listen((e) {
      if (!mounted) return;
      switch (e.kind) {
        case ServerEventKind.scan:
          setState(() => _scan = e);
        case ServerEventKind.updated ||
            ServerEventKind.lagged ||
            ServerEventKind.connected ||
            // Off, or only the stream broke: it is asked.
            ServerEventKind.disconnected:
          unawaited(_reload());
        case ServerEventKind.serverFound:
          final id = e.serverId;
          if (id != null) {
            setState(() => _newServers[id] = e.serverName ?? id);
          }
        case ServerEventKind.other:
          break;
      }
    }, onError: (Object _) {});
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final s = _session;
    if (s == null) return;
    try {
      final status = await s.status();
      if (!mounted) return;
      setState(() {
        _status = status;
        _away = false;
        _revision++;
        if (!status.scanRunning) _scan = null;
      });
    } on ServerAdminException catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.code == ServerErrorCode.network) {
          // The phrase of the page says it.
          _away = true;
        } else {
          _error = serverErrorText(context.l10n, e);
        }
      });
    } catch (_) {
      if (mounted) setState(() => _away = true);
    }
  }

  /// How the server is, in one phrase, and a line under it. The worst first:
  /// nobody is told that all is well while a folder is not.
  ({String phrase, String detail, bool failed}) _state(BuildContext context) {
    final l = context.l10n;
    final status = _status;
    final address = widget.source.address;
    if (_away) {
      return (
        phrase: l.serverManageStatusAway,
        detail: l.serverManageStatusAwayHint,
        failed: true,
      );
    }
    if (status == null) {
      return (
        phrase: _error == null
            ? l.serverSetupChecking
            : l.serverManageStatusAway,
        detail: address,
        failed: _error != null,
      );
    }
    if (_scanning) {
      // A rescan counts from zero: until it has found something, what the
      // server already has.
      final found = _scan?.filesFound ?? status.filesFound;
      final files = found > 0
          ? found
          : status.libraries.fold(0, (sum, lib) => sum + lib.files);
      return (
        phrase: l.serverManageStatusScanning,
        detail: l.serverSetupScanFiles(files),
        failed: false,
      );
    }
    final bad = [
      for (final lib in status.libraries)
        if (lib.lastError != null || lib.closedFolder != null) lib.name,
    ];
    if (bad.isNotEmpty) {
      return (
        phrase: l.serverManageStatusFolders(bad.length),
        detail: bad.join(', '),
        failed: true,
      );
    }
    return (phrase: l.serverManageStatusIdle, detail: address, failed: false);
  }

  Future<void> _signIn() async {
    final link = Services.read(context).serverSetup;
    if (link == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await link.signIn(
        address: widget.source.address,
        fingerprint: widget.source.tlsPin,
        name: _user.text.trim(),
        password: _password.text,
      );
      _password.clear();
      if (!mounted) return;
      Services.read(context).serverSessions.keep(session);
      _start(session);
    } catch (e) {
      if (mounted) setState(() => _error = serverErrorText(context.l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _act(Future<void> Function(ServerSession s) call) async {
    final s = _session;
    if (s == null) return;
    setState(() => _error = null);
    try {
      await call(s);
      await _reload();
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = serverErrorText(context.l10n, e, folders: true),
        );
      }
    }
  }

  Future<void> _rescan([int? library]) {
    _asked?.cancel();
    _asked = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() {});
    });
    return _act((s) => s.rescan(library));
  }

  Future<void> _addFolder() async {
    final s = _session;
    if (s == null) return;
    final taken = {
      for (final lib in _status?.libraries ?? const <ServerLibrary>[])
        ?lib.path,
    };
    // LIB-031: the app sorts what a folder holds, so nothing is asked; the
    // type (music, own videos…) can still be told as an optional hint.
    var tell = false;
    final picked = await showKForm<ChosenFolder>(
      context: context,
      maxWidth: 600,
      builder: (dialog) => FormWindow(
        title: dialog.l10n.serverManageAddFolder,
        children: [
          ServerFolderPicker(
            session: s,
            taken: taken,
            onPick: (folder) async {
              final kind = tell
                  ? await askServerFolderKind(dialog, folder.name)
                  : ServerFolderKind.auto;
              if (kind != null && dialog.mounted) {
                Navigator.pop(dialog, ChosenFolder(folder: folder, kind: kind));
              }
            },
          ),
          const SizedBox(height: 10),
          StatefulBuilder(
            builder: (context, setTell) => FormSwitch(
              key: const ValueKey('server-add-kind-hint'),
              title: context.l10n.serverSetupKindChange,
              value: tell,
              onChanged: (v) => setTell(() => tell = v),
            ),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    final l = context.l10n;
    final existing = [
      for (final lib in _status?.libraries ?? const <ServerLibrary>[]) lib.name,
    ];
    final name = uniqueLibraryName(
      chosenLibraryName(l, picked, [picked]),
      picked.folder,
      existing,
    );
    await _act(
      (s) =>
          s.addLibrary(name: name, path: picked.folder.path, kind: picked.kind),
    );
  }

  Future<void> _remove(ServerLibrary lib) async {
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: lib.name,
      message: l.serverManageRemoveConfirm(lib.name),
      confirmLabel: l.serverManageRemove,
      confirmKey: const ValueKey('server-remove-confirm'),
    );
    if (ok) await _act((s) => s.removeLibrary(lib.id));
  }

  Widget _trouble(BuildContext context) => switch (_error) {
    final e? => FormTrouble(
      child: CalmErrorText(
        e,
        textKey: const ValueKey('server-manage-error'),
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    ),
    null => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: const ValueKey('server-manage'),
    child: _session == null ? _signInPage(context) : _page(context),
  );

  /// PKG-001: «обновите приложение» / «обновите сервер».
  Widget _compat() => ServerCompatNotice(
    address: widget.source.address,
    fingerprint: widget.source.tlsPin,
  );

  /// SRV-013, SRV-029: the way to the server outside the home, closed: it
  /// works by itself. No owner sign-in needed.
  Widget? _remote(BuildContext context) =>
      switch (Services.of(context).remoteAccess) {
        final link? => ServerMore(
          link: link,
          sourceId: widget.source.id,
          open: widget.more,
        ),
        null => null,
      };

  Widget _signInPage(BuildContext context) {
    final l = context.l10n;
    final height = KDensity.of(context).isTv ? 100.0 : 112.0;
    return StagePage(
      place: 'sign-in',
      name: widget.source.name,
      art: DevicePath(
        maxWidth: 420,
        from: DeviceArt(kind: thisDeviceKind(context), height: height),
        to: DeviceArt(kind: SyncDeviceKind.server, height: height, busy: _busy),
        state: _busy
            ? PathState.busy
            : _error != null
            ? PathState.broken
            : PathState.idle,
      ),
      title: l.serverManageSignInTitle,
      lead: l.serverManageSignInBody,
      children: [
        _compat(),
        KField(
          fieldKey: const ValueKey('server-manage-user'),
          label: l.serverSetupOwnerName,
          controller: _user,
          enabled: !_busy,
        ),
        KField(
          fieldKey: const ValueKey('server-manage-password'),
          label: l.serverSetupPassword,
          controller: _password,
          enabled: !_busy,
          autofocus: true,
          secret: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _busy ? null : _signIn(),
        ),
        _trouble(context),
        FormFrame(
          sheet: KDensity.of(context).isCompact(context),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FormAction(
              key: const ValueKey('server-manage-sign-in'),
              icon: Icons.login_rounded,
              label: l.serverManageSignIn,
              busy: _busy,
              onPressed: _signIn,
            ),
          ),
        ),
        if (_remote(context) case final remote?) ...[
          const SizedBox(height: 18),
          remote,
        ],
      ],
    );
  }

  Widget _page(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final session = _session!;
    final status = _status;
    final how = _state(context);
    final running = _scanning;
    final services = Services.of(context);
    final sections = <Widget>[
      _compat(),
      // SRV-023: «Найден новый сервер» from this server's event.
      for (final e in _newServers.entries)
        if (!services.dismissedServerNotices.contains(e.key))
          ThingRow(
            key: ValueKey('server-manage-new-${e.key}'),
            picture: const DeviceArt(kind: SyncDeviceKind.server, height: 48),
            title: l.serverSetupBannerLine(e.value),
            trailing: const RowChevron(),
            onTap: () => openNewServer(context, e.key),
          ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
        child: _trouble(context),
      ),
      if (status != null || !_away) RowsHeading(l.serverManageLibraries),
      if (status?.mayChangeFiles ?? false)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Text(
            l.serverFolderMayChange,
            key: const ValueKey('server-manage-may-change'),
            style: rowDetailStyle(context)
                ?.copyWith(color: KColors.statusProblem),
          ),
        ),
      if (status == null)
        // Nothing is on its way while it does not answer.
        _away || _error != null
            ? const SizedBox.shrink()
            : const WorkWaiting(rows: 3)
      else if (status.libraries.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            l.serverSetupFoldersNone,
            key: const ValueKey('server-manage-empty'),
            style: rowDetailStyle(context),
          ),
        )
      else
        for (final lib in status.libraries)
          _LibraryRow(
            key: ValueKey('server-library-${lib.id}'),
            library: lib,
            onRescan: () => _rescan(lib.id),
            onRemove: lib.editable ? () => _remove(lib) : null,
          ),
      // SRV-030: what was deleted and can still come back.
      ServerTrashSection(
        session: session,
        revision: _revision,
        onRestored: () =>
            unawaited(Services.read(context).scan(sourceId: widget.source.id)),
      ),
      // UI-086: what the server runs on, what is free.
      ServerMachineSection(
        session: session,
        revision: _revision,
        onRenamed: (before, now) async {
          // The source takes the new name and syncs it to the other devices;
          // a name of its own, given by hand, stays.
          final m = services.managedSource(widget.source.id);
          if (m == null || m.name != before) return;
          await services.updateSource(m.id, draftOf(m, name: now));
        },
      ),
      // SYNC-023: the family syncs through this server.
      ServerSyncSection(
        session: session,
        revision: _revision,
        fingerprint: widget.source.tlsPin,
      ),
      // UI-064: the server's AniDB account (SRV-024).
      ServerAnidbSection(session: session, revision: _revision),
      // SRV-016: the server records Twitch broadcasts by itself.
      if (AppFlavor.twitchArchive)
        ServerTwitchSection(session: session, revision: _revision),
      // DIST-035: only on a server with Kinolune OS.
      ServerOsSection(session: session, revision: _revision),
      if (_remote(context) case final remote?)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 18, 12, 0),
          child: remote,
        ),
    ];
    return WorkPage(
      title:
          services.managedSource(widget.source.id)?.name ?? widget.source.name,
      measure: 860,
      slivers: [
        // How the server is, in one sentence, and the one thing to do.
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 4, 12, d.isTv ? 8 : 16),
            child: LayoutBuilder(
              builder: (context, box) {
                final large = MediaQuery.textScalerOf(context).scale(10) / 10;
                final narrow = box.maxWidth / large < 560;
                final art = DeviceArt(
                  kind: SyncDeviceKind.server,
                  height: narrow ? 104 : 124,
                  lit: status != null && !_away,
                  busy: running && !_away,
                );
                final words = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        how.phrase,
                        key: const ValueKey('server-manage-status'),
                        style: theme.headlineSmall,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      how.detail,
                      key: const ValueKey('server-manage-detail'),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: rowDetailStyle(context),
                    ),
                  ],
                );
                final actions = Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    // One white action: what helps now.
                    if (_away)
                      KButton(
                        key: const ValueKey('server-manage-retry'),
                        autofocus: true,
                        lens: true,
                        icon: Icons.refresh_rounded,
                        label: l.commonScreenErrorRetry,
                        onPressed: () => unawaited(_reload()),
                      )
                    else ...[
                      KButton(
                        key: const ValueKey('server-manage-add'),
                        autofocus: true,
                        lens: true,
                        icon: Icons.create_new_folder_outlined,
                        label: l.serverManageAddFolder,
                        onPressed: _addFolder,
                      ),
                      KButton(
                        key: const ValueKey('server-manage-rescan-all'),
                        tall: true,
                        icon: Icons.refresh_rounded,
                        label: l.serverManageRescanAll,
                        onPressed: _rescan,
                      ),
                    ],
                  ],
                );
                return narrow
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              art,
                              const SizedBox(width: 20),
                              Expanded(child: words),
                            ],
                          ),
                          const SizedBox(height: 20),
                          actions,
                        ],
                      )
                    : Row(
                        children: [
                          art,
                          const SizedBox(width: 28),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                words,
                                const SizedBox(height: 18),
                                actions,
                              ],
                            ),
                          ),
                        ],
                      );
              },
            ),
          ),
        ),
        SliverList.list(children: sections),
      ],
    );
  }
}

class _LibraryRow extends StatelessWidget {
  const _LibraryRow({
    super.key,
    required this.library,
    required this.onRescan,
    this.onRemove,
  });

  final ServerLibrary library;
  final VoidCallback onRescan;

  /// Null for a library of the server's config file.
  final VoidCallback? onRemove;

  Future<void> _menu(BuildContext at) async {
    final l = at.l10n;
    final act = await showLongPressMenu<VoidCallback>(
      at,
      label: library.name,
      anchor: globalBoxOf(at),
      sections: [
        [
          LongPressMenuAction(
            value: onRescan,
            key: ValueKey('server-library-rescan-${library.id}'),
            icon: Icons.refresh_rounded,
            label: l.serverManageRescan,
          ),
        ],
        [
          if (onRemove case final remove?)
            LongPressMenuAction(
              value: remove,
              key: ValueKey('server-library-remove-${library.id}'),
              icon: Icons.delete_outline_rounded,
              label: l.serverManageRemove,
              destructive: true,
            ),
        ],
      ],
    );
    act?.call();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final failed = library.lastError;
    final closed = library.closedFolder;
    return ThingRow(
      picture: ThingPicture(
        icon: switch (library.content) {
          'music' => Icons.library_music_outlined,
          'personal' => Icons.folder_special_outlined,
          _ => Icons.video_library_outlined,
        },
        tone: failed == null && closed == null ? null : KColors.statusProblem,
      ),
      title: library.name,
      detail: [
        // Nothing for lack of rights is not "nothing there".
        if (closed != null && library.files == 0)
          l.serverFolderNoAccess
        else
          l.serverSetupScanFiles(library.files),
        ?library.path,
        if (!library.editable) l.serverManageConfigLibrary,
      ].join(' · '),
      below: closed != null
          ? Padding(
              padding: const EdgeInsets.only(top: 2),
              child: ClosedFolderHelp(
                path: closed,
                command: library.openCommand,
                disk: library.closedDisk,
              ),
            )
          : failed == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                serverFolderProblem(l, failed),
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: rowDetailStyle(context)
                    ?.copyWith(color: KColors.textPrimary),
              ),
            ),
      onMenu: (_) => unawaited(_menu(context)),
      actions: [
        Builder(
          builder: (at) => RowButton(
            key: ValueKey('server-library-more-${library.id}'),
            icon: Icons.more_horiz_rounded,
            label: '${l.commonMore}: ${library.name}',
            onPressed: () => unawaited(_menu(at)),
          ),
        ),
      ],
    );
  }
}
