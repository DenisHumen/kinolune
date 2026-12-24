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
import 'server_os_section.dart';
import 'server_compat_notice.dart';
import 'server_family_screen.dart';
import 'server_owner_session.dart';
import 'server_remote_section.dart';
import 'server_setup_screen.dart';
import 'server_sync_section.dart';
import 'server_twitch_section.dart';
import '../widgets/k_overlays.dart';
import '../widgets/calm_error.dart';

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
      subtitle: l.settingsServerSubtitle,
      children: [
        if (servers.isEmpty)
          Padding(
            // In the title column of the header and of the rows below.
            padding: const EdgeInsets.fromLTRB(50, 8, 0, 8),
            child: Text(
              l.settingsServerNone,
              key: const ValueKey('settings-server-none'),
              // The same size as the other notes in the section cards.
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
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
        const FoundKinoluneServers(),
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsSwitchTile(
      key: const ValueKey('settings-server-notice'),
      icon: Icons.notifications_outlined,
      title: l.serverManageNoticeSwitch,
      subtitle: l.serverManageNoticeSwitchSubtitle,
      value: _on,
      onChanged: (on) {
        setState(() => _on = on);
        unawaited(widget.notices.setEnabled(on));
      },
    );
  }
}

class ServerManageScreen extends StatefulWidget {
  const ServerManageScreen({super.key, required this.source});

  /// The server as a source of this device (SRV-006).
  final ManagedSource source;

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
            ServerEventKind.connected:
          unawaited(_reload());
        case ServerEventKind.serverFound:
          final id = e.serverId;
          if (id != null) {
            setState(() => _newServers[id] = e.serverName ?? id);
          }
        case ServerEventKind.disconnected || ServerEventKind.other:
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
        _revision++;
        if (!status.scanRunning) _scan = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = serverErrorText(context.l10n, e));
    }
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
    final picked = await showKDialog<ChosenFolder>(
      context: context,
      builder: (dialog) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600, maxHeight: 640),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                StatefulBuilder(
                  builder: (context, setTell) => SwitchListTile.adaptive(
                    key: const ValueKey('server-add-kind-hint'),
                    contentPadding: EdgeInsets.zero,
                    secondary: const Icon(Icons.tune),
                    title: Text(context.l10n.serverSetupKindChange),
                    value: tell,
                    onChanged: (v) => setTell(() => tell = v),
                  ),
                ),
                ServerFolderPicker(
                  session: s,
                  taken: taken,
                  onPick: (folder) async {
                    final kind = tell
                        ? await askServerFolderKind(dialog, folder.name)
                        : ServerFolderKind.auto;
                    if (kind != null && dialog.mounted) {
                      Navigator.pop(
                        dialog,
                        ChosenFolder(folder: folder, kind: kind),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
        ),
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
    final ok = await showKDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        content: Text(l.serverManageRemoveConfirm(lib.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('server-remove-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l.serverManageRemove),
          ),
        ],
      ),
    );
    if (ok == true) await _act((s) => s.removeLibrary(lib.id));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final session = _session;
    final status = _status;
    final children = <Widget>[
      // PKG-001: «обновите приложение» / «обновите сервер».
      ServerCompatNotice(
        address: widget.source.address,
        fingerprint: widget.source.tlsPin,
      ),
    ];
    if (session == null) {
      children.addAll([
        Text(l.serverManageSignInTitle, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(
          l.serverManageSignInBody,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: KColors.textSecondary,
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('server-manage-user'),
          controller: _user,
          enabled: !_busy,
          autocorrect: false,
          decoration: InputDecoration(labelText: l.serverSetupOwnerName),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('server-manage-password'),
          controller: _password,
          enabled: !_busy,
          autofocus: true,
          obscureText: true,
          decoration: InputDecoration(labelText: l.serverSetupPassword),
          onSubmitted: (_) => _busy ? null : _signIn(),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: KButton(
            key: const ValueKey('server-manage-sign-in'),
            primary: true,
            icon: Icons.login,
            label: l.serverManageSignIn,
            onPressed: _busy ? null : _signIn,
          ),
        ),
      ]);
    } else {
      final scan = _scan;
      final running = status?.scanRunning ?? false;
      final services = Services.of(context);
      children.addAll([
        // SRV-023: «Найден новый сервер» from this server's event.
        for (final e in _newServers.entries)
          if (!services.dismissedServerNotices.contains(e.key))
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: KButton(
                key: ValueKey('server-manage-new-${e.key}'),
                primary: true,
                icon: Icons.dns_outlined,
                label: l.serverSetupBannerLine(e.value),
                onPressed: () => openNewServer(context, e.key),
              ),
            ),
        Row(
          children: [
            Icon(running ? Icons.sync : Icons.check_circle_outline),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                running
                    ? l.serverManageStatusScanning
                    : l.serverManageStatusIdle,
                key: const ValueKey('server-manage-status'),
                style: theme.textTheme.titleMedium,
              ),
            ),
          ],
        ),
        if (running) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: scan?.progress),
          const SizedBox(height: 4),
          Text(
            l.serverSetupScanFiles(scan?.filesFound ?? status!.filesFound),
            style: theme.textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 20),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            KButton(
              key: const ValueKey('server-manage-add'),
              autofocus: true,
              primary: true,
              icon: Icons.create_new_folder_outlined,
              label: l.serverManageAddFolder,
              onPressed: _addFolder,
            ),
            KButton(
              key: const ValueKey('server-manage-rescan-all'),
              icon: Icons.refresh,
              label: l.serverManageRescanAll,
              onPressed: () => _act((s) => s.rescan()),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Text(l.serverManageLibraries, style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        if (status == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: LinearProgressIndicator(),
          )
        else if (status.libraries.isEmpty)
          Text(
            l.serverSetupFoldersNone,
            key: const ValueKey('server-manage-empty'),
          )
        else
          for (final lib in status.libraries)
            _LibraryRow(
              key: ValueKey('server-library-${lib.id}'),
              library: lib,
              onRescan: () => _act((s) => s.rescan(lib.id)),
              onRemove: lib.editable ? () => _remove(lib) : null,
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
      ]);
    }
    // SRV-013: this device reaching the server outside the home; no owner
    // sign-in needed.
    if (Services.of(context).remoteAccess case final link?) {
      children.add(ServerRemoteSection(link: link, sourceId: widget.source.id));
    }
    if (_error case final e?) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: CalmErrorText(
            e,
            textKey: const ValueKey('server-manage-error'),
            style: theme.textTheme.bodyMedium,
          ),
        ),
      );
    }
    return Scaffold(
      key: const ValueKey('server-manage'),
      appBar: AppBar(title: Text(widget.source.name)),
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        child: FocusTraversalGroup(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  d.pageInsets.left,
                  16,
                  d.pageInsets.right,
                  d.bottomOf(context) + 24,
                ),
                children: children,
              ),
            ),
          ),
        ),
      ),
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final lines = [
      l.serverSetupScanFiles(library.files),
      ?library.path,
      if (!library.editable) l.serverManageConfigLibrary,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(switch (library.content) {
            'music' => Icons.library_music_outlined,
            'personal' => Icons.folder_special_outlined,
            _ => Icons.video_library_outlined,
          }),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(library.name, style: theme.textTheme.titleMedium),
                Text(
                  lines.join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: KColors.textSecondary,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (library.lastError case final e?)
                  CalmErrorText(
                    l.serverSetupErrorOther(e),
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('server-library-rescan-${library.id}'),
            tooltip: l.serverManageRescan,
            icon: const Icon(Icons.refresh),
            onPressed: onRescan,
          ),
          if (onRemove != null)
            IconButton(
              key: ValueKey('server-library-remove-${library.id}'),
              tooltip: l.serverManageRemove,
              icon: const Icon(Icons.delete_outline),
              onPressed: onRemove,
            ),
        ],
      ),
    );
  }
}
