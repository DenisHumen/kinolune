// SPDX-License-Identifier: MPL-2.0
//
// Adding and editing sources (UI-005): sources found on the network first,
// then the kinds that can be added by hand; forms for a local folder, SMB
// and WebDAV, sign-in to a Jellyfin or Emby server (NET-014, NET-015), a
// Subsonic music server with a password or an API key (NET-016), a
// UPnP/DLNA server (found on the network or by address) and an M3U
// playlist link or file, both without a login (NET-018), sign-in to a
// Plex server with a code at plex.tv/link (NET-012), a Nextcloud with the
// sign-in in the browser (NET-025) and cloud storages:
// MEGA, Google Drive, OneDrive, Dropbox (NET-017). Windows shares, Plex,
// Jellyfin and Emby servers found on the network (NET-010) prefill their
// forms. Other kinds are listed as "soon".

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../errors/error_view.dart';
import '../errors/friendly_errors.dart';
import '../flavor.dart';
import '../integration/library.dart';
import '../platform/local_path.dart';
import '../platform/picked_playlist.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/discovery.dart';
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_overlap.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/format.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_waiting.dart';
import '../widgets/k_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/waiting.dart' show WaitingFields;
import 'cloud_source_form.dart';
import 'jellyfin_source_form.dart';
import 'kinolune_source_form.dart';
import 'nextcloud_source_form.dart';
import 'plex_source_form.dart';
import 'server_tour_screen.dart';
import 'smb_setup.dart';
import '../widgets/calm_error.dart';
import '../widgets/shift_guard.dart';
import '../platform/folder_access.dart';
import '../platform/storage_access.dart';

/// Opens the add flow. With [type] the kind chooser is skipped; with
/// [discovered] (a share from [SourceKindList]) the form is prefilled.
/// After a source is added it is checked and — if it goes to the library —
/// scanned.
Future<MediaSource?> showAddSourceDialog(
  BuildContext context, {
  bool scanAfter = true,
  SourceType? type,
  DiscoveredSource? discovered,
}) async {
  final services = Services.read(context);
  if (services.leaveDemo case final leave?) {
    await showKDialog<void>(
      context: context,
      builder: (c) => KWindow(
        title: c.l10n.demoOwnTitle,
        message: c.l10n.demoOwnText,
        actions: [
          KButton(
            label: c.l10n.commonCancel,
            onPressed: () => Navigator.pop(c),
          ),
          KButton(
            key: const ValueKey('add-source-leave-demo'),
            autofocus: KDensity.of(c).isTv,
            primary: true,
            label: c.l10n.demoLeave,
            onPressed: leave,
          ),
        ],
      ),
    );
    return null;
  }
  final added = await showKForm<ManagedSource>(
    context: context,
    builder: (_) => AddSourceDialog(
      initialType: type ?? discovered?.type,
      initialDiscovered: discovered,
    ),
  );
  if (added == null) return null;
  return _afterAdd(services, added, scan: scanAfter);
}

/// Checks a new source and — if it goes to the library — scans it.
MediaSource? _afterAdd(
  AppServices services,
  ManagedSource added, {
  bool scan = true,
}) {
  unawaited(_checkQuietly(services, added.id));
  if (scan && added.type.indexable && added.scanIntoLibrary) {
    unawaited(services.scan(sourceId: added.id));
  }
  return services.sources.where((s) => s.id == added.id).firstOrNull;
}

/// «Добавить» on a source found on the network (UI-042). What needs no
/// answer is added at once and scanned: a DLNA server, or an SMB server
/// whose guest sees exactly one shared folder and may open it. Anything
/// else opens its own form prefilled ([showAddSourceDialog]) — for SMB the
/// sign-in step, for Plex the plex.tv code, for Jellyfin and Emby the
/// login — so the user is asked only what the server needs. The content
/// type is never asked: the core tells it (ADR-0099).
Future<MediaSource?> addDiscoveredSource(
  BuildContext context,
  DiscoveredSource found,
) async {
  final services = Services.read(context);
  ManagedSource? added;
  try {
    final draft = await quickSourceDraft(services.sourceManager, found);
    if (draft != null) added = await services.createSource(draft);
  } on SourceException {
    // The form below tells what is wrong, in its own words.
    added = null;
  }
  if (added != null) return _afterAdd(services, added);
  if (!context.mounted) return null;
  return showAddSourceDialog(context, discovered: found);
}

/// The source [found] becomes without a question, or null when the user
/// has to answer something (a login, a folder among several, a code).
/// Throws [SourceException] when the server cannot be asked.
@visibleForTesting
Future<SourceDraft?> quickSourceDraft(
  SourceManager manager,
  DiscoveredSource found,
) async {
  if (!manager.creatableTypes.contains(found.type)) return null;
  final stable = found.stableName;
  switch (found.type) {
    case SourceType.dlna:
      final address = dlnaAddress(found.url ?? '').address;
      if (address == null) return null;
      return SourceDraft(
        type: SourceType.dlna,
        name: found.name,
        address: address,
        lanName: stable == null || stable.isEmpty ? null : stable,
      );
    case SourceType.smb:
      if (!manager.canBrowseSmb) return null;
      final host = splitSmb(found.url ?? '')?.host ?? found.host;
      if (host.isEmpty) return null;
      final guest = SmbLogin(server: host, username: '', password: '');
      final shares = [
        for (final s in await manager.smbShares(guest))
          // `IPC$`, `ADMIN$`, `C$`: not folders for people.
          if (!s.name.endsWith(r'$')) s.name,
      ];
      if (shares.length != 1) return null;
      final share = shares.single;
      // Listed is not opened: the guest must really get in.
      await manager.smbListFolder(guest, share, '');
      final address = smbAddress(host: host, share: share).address;
      if (address == null) return null;
      return SourceDraft(
        type: SourceType.smb,
        name: '${found.name} · $share',
        address: address,
        sync: SourceSyncMode.password,
        lanName: stable == null || stable.isEmpty ? null : stable,
      );
    default:
      return null;
  }
}

/// Whether [found], a whole server, is a source already (BUG-615): the list
/// said «Добавить» about it, and the tap opened a form that refused it. A
/// Windows share is only a computer, which may hold more folders.
@visibleForTesting
bool foundAlready(Iterable<ManagedSource> known, DiscoveredSource found) {
  final url = found.url;
  if (url == null ||
      !(found.type == SourceType.dlna || found.type.mediaServer)) {
    return false;
  }
  return known.any(
    (m) =>
        networkOverlap(
          m,
          type: found.type,
          address: url,
          username: m.username,
          lanName: found.stableName,
        ) !=
        null,
  );
}

Future<void> _checkQuietly(AppServices services, String id) async {
  try {
    await services.checkSource(id);
  } on SourceException {
    // The result is in the source status.
  }
}

/// Opens the form of an existing source.
Future<ManagedSource?> showEditSourceDialog(
  BuildContext context,
  ManagedSource source,
) => showKForm<ManagedSource>(
  context: context,
  builder: (_) => source.type.mediaServer
      ? JellyfinSourceForm(server: source.type, initial: source)
      : source.type.cloud
      ? CloudSourceForm(type: source.type, initial: source)
      : source.type.plexServer
      ? PlexSourceForm(initial: source)
      : source.type.nextcloudServer
      ? NextcloudSourceForm(initial: source)
      : source.type.ownServer
      ? KinoluneSourceForm(initial: source)
      : SourceForm(type: source.type, initial: source),
);

/// «Добавить этот сервер» for a Kinolune server on the network that is set
/// up already (SRV-021): the sign-in form with its address and the
/// certificate it announced, then the scan.
Future<MediaSource?> addFoundKinoluneServer(
  BuildContext context,
  DiscoveredServer server, {
  String? username,
  String? password,
}) async {
  final services = Services.read(context);
  final added = await showKForm<ManagedSource>(
    context: context,
    builder: (_) => KinoluneSourceForm(
      found: server,
      username: username,
      password: password,
    ),
  );
  if (added == null) return null;
  return _afterAdd(services, added);
}

/// Kind chooser, then the form of the chosen kind.
class AddSourceDialog extends StatefulWidget {
  const AddSourceDialog({super.key, this.initialType, this.initialDiscovered});

  final SourceType? initialType;

  /// A share found on the network that prefills the form.
  final DiscoveredSource? initialDiscovered;

  @override
  State<AddSourceDialog> createState() => _AddSourceDialogState();
}

class _AddSourceDialogState extends State<AddSourceDialog> {
  SourceType? _type;
  SourcePlace? _place;
  DiscoveredSource? _found;

  /// A found server that is being added in one tap.
  String? _adding;

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
    _found = widget.initialDiscovered;
  }

  /// A server without a login is added at once; anything else goes on to its
  /// own question, filled in. An SMB server too: what it shows a guest may be
  /// a part of it, and the rest would be missed without a word.
  Future<void> _pickFound(DiscoveredSource d) async {
    if (_adding != null) return;
    if (!_oneTap(d)) {
      setState(() {
        _type = d.type;
        _found = d;
      });
      return;
    }
    final services = Services.read(context);
    setState(() => _adding = foundSourceId(d));
    try {
      final draft = await quickSourceDraft(services.sourceManager, d);
      if (draft != null) {
        final added = await services.createSource(draft);
        if (mounted) Navigator.of(context).pop(added);
        return;
      }
    } on SourceException {
      // The form tells what is wrong, in its own words.
    }
    if (!mounted) return;
    setState(() {
      _adding = null;
      _type = d.type;
      _found = d;
    });
  }

  @override
  Widget build(BuildContext context) {
    final type = _type;
    if (type == null) {
      final place = _place;
      return place == null
          ? _PlaceChooser(
              adding: _adding,
              onFound: _pickFound,
              onType: (t) => setState(() => _type = t),
              onPlace: (p) => setState(() => _place = p),
            )
          : _KindChooser(
              place: place,
              onBack: () => setState(() => _place = null),
              onPick: (t) => setState(() => _type = t),
            );
    }
    final back = widget.initialType == null
        ? () => setState(() {
            _type = null;
            _found = null;
          })
        : null;
    return _waits
        ? _WhenJoined(
            type: type,
            form: (context) => _form(context, type, back),
            onBack: back,
          )
        : _form(context, type, back);
  }

  /// Opened while the services were still joining (UI-076).
  late final bool _waits = !Services.read(context).joined;

  Widget _form(BuildContext context, SourceType type, VoidCallback? back) =>
      type.mediaServer
      ? JellyfinSourceForm(server: type, discovered: _found, onBack: back)
      : type.plexServer
      ? PlexSourceForm(discovered: _found, onBack: back)
      // NET-025: Nextcloud signs in in the browser.
      : type.nextcloudServer
      ? NextcloudSourceForm(onBack: back)
      // SRV-006: the own server signs in with its certificate.
      : type.ownServer
      ? KinoluneSourceForm(onBack: back)
      // NET-017: clouds sign in (browser or MEGA), no address form.
      : type.cloud
      ? CloudSourceForm(type: type, onBack: back)
      // UI-028: SMB step by step (server, sign in, pick the folder).
      : type == SourceType.smb &&
            Services.read(context).sourceManager.canBrowseSmb
      ? SmbSetupFlow(discovered: _found, onBack: back)
      : SourceForm(type: type, discovered: _found, onBack: back);
}

/// Where files can lie, in the words of people and not of protocols
/// (DSN-054). A playlist is none of them and has a row of its own.
enum SourcePlace {
  network([
    SourceType.smb,
    SourceType.webdav,
    SourceType.nfs,
    SourceType.sftp,
    SourceType.ftp,
  ]),
  server([
    SourceType.kinolune,
    SourceType.plex,
    SourceType.jellyfin,
    SourceType.emby,
    SourceType.subsonic,
    SourceType.dlna,
  ]),
  cloud([
    SourceType.gdrive,
    SourceType.onedrive,
    SourceType.dropbox,
    SourceType.mega,
    SourceType.nextcloud,
  ]);

  const SourcePlace(this.types);

  final List<SourceType> types;

  /// The kinds of it this build can add.
  List<SourceType> open(AppLocalizations l, AppServices services) => [
    for (final t in types)
      if (sourceKindBadge(l, services, t) == null && _hasKey(services, t)) t,
  ];

  /// Only the list leaves a cloud out: a source of it from another device
  /// still signs in.
  static bool _hasKey(AppServices services, SourceType t) =>
      AppFlavor.keylessServices ||
      !(services.cloud?.providers() ?? const []).any(
        (p) => p.type == t && p.oauth && !p.configured,
      );

  String label(AppLocalizations l) => switch (this) {
    network => l.sourcesPlaceNetwork,
    server => l.sourcesPlaceServer,
    cloud => l.sourcesPlaceCloud,
  };

  IconData get icon => switch (this) {
    network => Icons.lan_outlined,
    server => Icons.dns_outlined,
    cloud => Icons.cloud_outlined,
  };
}

/// Whether nothing has to be asked to add [d].
bool _oneTap(DiscoveredSource d) => d.type == SourceType.dlna;

/// One [d] among the found ones.
String foundSourceId(DiscoveredSource d) =>
    '${d.type.name}-${d.url ?? '${d.host}:${d.port ?? ''}'}';

/// A name without the word «server»: a list of them reads «Plex, Emby».
String _shortName(AppLocalizations l, SourceType t) => switch (t) {
  SourceType.plex => 'Plex', // l10n-ignore
  SourceType.jellyfin => 'Jellyfin', // l10n-ignore
  SourceType.emby => 'Emby', // l10n-ignore
  SourceType.subsonic => 'Subsonic', // l10n-ignore
  SourceType.dlna => 'DLNA', // l10n-ignore
  SourceType.kinolune => 'Kinolune', // l10n-ignore
  _ => sourceTypeLabel(l, t),
};

/// What a kind is for, in a few words.
String? sourceKindHint(AppLocalizations l, SourceType t) => switch (t) {
  SourceType.smb => l.sourcesKindSmbHint,
  SourceType.webdav => l.sourcesKindWebdavHint,
  SourceType.nfs => l.sourcesKindNfsHint,
  SourceType.sftp => l.sourcesKindSftpHint,
  SourceType.ftp => l.sourcesKindFtpHint,
  SourceType.nextcloud => l.sourcesKindNextcloudHint,
  SourceType.subsonic => l.sourcesKindSubsonicHint,
  SourceType.dlna => l.sourcesKindDlnaHint,
  SourceType.kinolune => l.sourcesKindKinoluneHint,
  SourceType.mega => l.sourcesKindMegaHint,
  SourceType.gdrive ||
  SourceType.onedrive ||
  SourceType.dropbox => l.sourcesKindCloudHint,
  SourceType.playlist => l.sourcesKindPlaylistHint,
  _ => null,
};

/// The form of a source whose client opens after the first screen (UI-076):
/// waits for it, and says so when this build has none after all.
class _WhenJoined extends StatelessWidget {
  const _WhenJoined({required this.type, required this.form, this.onBack});

  final SourceType type;
  final WidgetBuilder form;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final badge = sourceKindBadge(l, services, type);
    if (services.joined && badge == null) return form(context);
    return FormWindow(
      title: sourceTypeLabel(l, type),
      onBack: onBack,
      onCancel: () => Navigator.of(context).pop(),
      children: [
        if (badge == null)
          const WaitingFields(key: ValueKey('source-form-waits'))
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(child: Text(badge)),
          ),
      ],
    );
  }
}

/// The first question: what was found on the network, one tap each, then
/// the places files can lie in. What this build cannot add is not offered.
class _PlaceChooser extends StatefulWidget {
  const _PlaceChooser({
    required this.onFound,
    required this.onType,
    required this.onPlace,
    required this.adding,
  });

  final ValueChanged<DiscoveredSource> onFound;
  final ValueChanged<SourceType> onType;
  final ValueChanged<SourcePlace> onPlace;

  /// [foundSourceId] of the one on its way in.
  final String? adding;

  @override
  State<_PlaceChooser> createState() => _PlaceChooserState();
}

class _PlaceChooserState extends State<_PlaceChooser> {
  /// One subscription while the list is shown: LAN browsing runs as long
  /// as someone listens (NET-020), so rebuilds must not restart it.
  Stream<List<DiscoveredSource>>? _found;

  /// Searched long enough to say that nothing answered.
  bool _quiet = false;
  Timer? _patience;

  /// The first found server: on a TV the remote goes to it when it comes, if
  /// it has not been moved yet.
  final _first = FocusNode(debugLabel: 'source-found-first');
  final _start = FocusNode(debugLabel: 'source-place-first');
  bool _met = false;

  void _meet() {
    if (_met) return;
    _met = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !KDensity.of(context).isTv) return;
      if (_start.hasFocus || FocusScope.of(context).focusedChild == null) {
        _first.requestFocus();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _patience = Timer(kSearchPatience, () {
      if (mounted) setState(() => _quiet = true);
    });
  }

  @override
  void dispose() {
    _patience?.cancel();
    _first.dispose();
    _start.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    if (!services.discovery.supported) return _window(context, null);
    return StreamBuilder<List<DiscoveredSource>>(
      stream: _found ??= services.discovery.watch(),
      builder: (context, snap) => _window(
        context,
        [
          // Kinds this build cannot add are hidden.
          for (final d in snap.data ?? const <DiscoveredSource>[])
            if (sourceKindBadge(context.l10n, services, d.type) == null) d,
        ],
        searching:
            !_quiet &&
            !snap.hasError &&
            snap.connectionState != ConnectionState.done,
      ),
    );
  }

  /// [found]: null where the network cannot be searched.
  Widget _window(
    BuildContext context,
    List<DiscoveredSource>? found, {
    bool searching = false,
  }) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final services = Services.of(context);
    final local = sourceKindBadge(l, services, SourceType.local) == null;
    final playlist = sourceKindBadge(l, services, SourceType.playlist) == null;
    final any = found?.isNotEmpty ?? false;
    final added = {
      for (final f in found ?? const <DiscoveredSource>[])
        if (foundAlready(services.managedSources, f)) f,
    };
    if (any) _meet();
    // BUG-157: found servers push the rows down under the finger.
    return ShiftGuard(
      revision: found?.length ?? 0,
      child: FormWindow(
        title: l.addSourceTitle,
        padded: false,
        children: [
          if (found != null) ...[
            if (any) ...[
              FormHeading(l.sourcesAddDiscovered),
              for (final (i, f) in found.indexed)
                ThingRow(
                  key: ValueKey('source-found-${foundSourceId(f)}'),
                  focusNode: i == 0 ? _first : null,
                  picture: ThingPicture(
                    sign: SourceTypeIcon(f.type),
                    busy: widget.adding == foundSourceId(f),
                  ),
                  title: f.name,
                  detail: [
                    _shortFound(l, f.type),
                    f.host,
                    if (added.contains(f)) l.onboardingFindAdded,
                  ].join(' · '),
                  // A media server may be added again for another user.
                  enabled:
                      !(added.contains(f) && f.type == SourceType.dlna) &&
                      (widget.adding == null ||
                          widget.adding == foundSourceId(f)),
                  onTap: () => widget.onFound(f),
                  trailing: added.contains(f) && f.type == SourceType.dlna
                      ? const Icon(Icons.check_rounded)
                      : _oneTap(f)
                      ? _AddMark(l.sourcesFoundAdd)
                      : const RowChevron(),
                ),
            ] else if (searching)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Row(
                  key: const ValueKey('sources-searching'),
                  children: [
                    const KWaiting(size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        l.sourcesFoundSearching,
                        style: rowDetailStyle(context),
                      ),
                    ),
                  ],
                ),
              ),
            FormHeading(l.sourcesPlaceWhere),
          ],
          if (local)
            ThingRow(
              key: const ValueKey('source-place-local'),
              focusNode: _start,
              autofocus: d.isTv && !any,
              picture: const ThingPicture(icon: Icons.folder_open_rounded),
              title: sourceTypeLabel(l, SourceType.local),
              detail: l.sourcesPlaceDeviceHint,
              onTap: () => widget.onType(SourceType.local),
              trailing: const RowChevron(),
            ),
          for (final p in SourcePlace.values)
            if (p.open(l, services) case final kinds when kinds.isNotEmpty)
              ThingRow(
                key: ValueKey('source-place-${p.name}'),
                autofocus: d.isTv && !any && !local,
                picture: ThingPicture(icon: p.icon),
                title: p.label(l),
                detail: p == SourcePlace.network
                    ? l.sourcesPlaceNetworkHint
                    : [for (final t in kinds) _shortName(l, t)].join(', '),
                onTap: () => widget.onPlace(p),
                trailing: const RowChevron(),
              ),
          if (playlist)
            ThingRow(
              key: const ValueKey('source-place-playlist'),
              picture: const ThingPicture(
                sign: SourceTypeIcon(SourceType.playlist),
              ),
              title: sourceTypeLabel(l, SourceType.playlist),
              detail: l.sourcesKindPlaylistHint,
              onTap: () => widget.onType(SourceType.playlist),
              trailing: const RowChevron(),
            ),
          // UI-058: who has nothing to choose here is shown how to get it.
          ThingRow(
            key: const ValueKey('source-tour'),
            picture: const ThingPicture(icon: Icons.live_help_outlined),
            title: l.tourEntry,
            detail: l.tourEntryHint,
            onTap: () {
              final nav = Navigator.of(context)..pop();
              unawaited(openServerTour(nav.context));
            },
            trailing: const RowChevron(),
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  static String _shortFound(AppLocalizations l, SourceType t) =>
      t == SourceType.smb ? 'SMB' : _shortName(l, t); // l10n-ignore
}

/// «Add» at the end of a found row: words of the row, not a button of its
/// own, the whole row does it.
class _AddMark extends StatelessWidget {
  const _AddMark(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final ink = RowInk.of(context);
    // Large text leaves the room to the name.
    if (MediaQuery.textScalerOf(context).scale(10) > 13) {
      return Icon(Icons.add_rounded, color: ink ?? KColors.textPrimary);
    }
    return ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: ink == null
              ? KColors.overlay(.14)
              : ink.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelLarge
              ?.copyWith(color: ink ?? KColors.textPrimary),
        ),
      ),
    );
  }
}

/// The second question: which of the kinds of [place].
class _KindChooser extends StatelessWidget {
  const _KindChooser({
    required this.place,
    required this.onBack,
    required this.onPick,
  });

  final SourcePlace place;
  final VoidCallback onBack;
  final ValueChanged<SourceType> onPick;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final kinds = place.open(l, Services.of(context));
    return FormWindow(
      title: place.label(l),
      onBack: onBack,
      place: place,
      padded: false,
      children: [
        for (final (i, t) in kinds.indexed)
          ThingRow(
            key: ValueKey('source-kind-${t.name}'),
            autofocus: d.isTv && i == 0,
            picture: ThingPicture(sign: SourceTypeIcon(t)),
            title: sourceTypeLabel(l, t),
            detail: sourceKindHint(l, t),
            onTap: () => onPick(t),
            trailing: const RowChevron(),
          ),
        const SizedBox(height: 4),
      ],
    );
  }
}

/// Why this build cannot add a source of kind [t] ("soon", "needs the
/// full core"), or null when it can.
String? sourceKindBadge(
  AppLocalizations l,
  AppServices services,
  SourceType t,
) {
  if (!SourceType.available.contains(t)) return l.sourcesSoon;
  // UI-076: not known yet; the form waits for its service.
  if (!services.joined) return null;
  // SMB everywhere through the core (libsmb2 in the APK, LIB-019); the v0
  // fallback manager cannot create it and says so.
  if (!services.sourceManager.creatableTypes.contains(t)) {
    return l.sourcesUnavailableReduced;
  }
  // NET-014: a media server needs the core's Jellyfin client.
  if (t.mediaServer && services.jellyfin == null) {
    return l.sourcesUnavailableReduced;
  }
  // NET-012: Plex needs the core's Plex client.
  if (t.plexServer && services.plex == null) {
    return l.sourcesUnavailableReduced;
  }
  // NET-025: Nextcloud needs the core's Nextcloud client.
  if (t.nextcloudServer && services.nextcloud == null) {
    return l.sourcesUnavailableReduced;
  }
  // NET-017: clouds need the core's cloud clients.
  if (t.cloud && services.cloud == null) {
    return l.sourcesUnavailableReduced;
  }
  // SRV-006: the own server needs the core's client.
  if (t.ownServer && services.kinolune == null) {
    return l.sourcesUnavailableReduced;
  }
  return null;
}

/// Readable error with the technical message under "Details".
class SourceErrorView extends StatelessWidget {
  const SourceErrorView({
    super.key,
    required this.code,
    this.detail,
    this.onFix,
    this.fix,
    this.fixKey,
    this.fixLabel,
    this.fixIcon,
    this.text,
  });

  /// Instead of the common words of [code].
  final String? text;

  /// The words and the icon of the action when it is a special one.
  final String? fixLabel;
  final IconData? fixIcon;

  final SourceErrorCode code;

  /// Overrides the action of [code] (e.g. «Повторить» for the list).
  final ErrorFix? fix;
  final String? detail;

  /// The «Исправить» action (UI-044, [sourceErrorFix]); null: no button.
  final VoidCallback? onFix;
  final Key? fixKey;

  @override
  Widget build(BuildContext context) => FriendlyErrorView(
    text: text ?? sourceErrorText(context.l10n, code),
    fix: fix ?? sourceErrorFix(code),
    onFix: onFix,
    fixKey: fixKey,
    fixLabel: fixLabel,
    fixIcon: fixIcon,
    details: sourceErrorDetail(detail),
    compact: true,
  );
}

/// Form of one source kind: add (no [initial]) or edit.
class SourceForm extends StatefulWidget {
  const SourceForm({
    super.key,
    required this.type,
    this.initial,
    this.discovered,
    this.onBack,
  });

  final SourceType type;
  final ManagedSource? initial;
  final DiscoveredSource? discovered;
  final VoidCallback? onBack;

  @override
  State<SourceForm> createState() => _SourceFormState();
}

class _SourceFormState extends State<SourceForm> {
  final _name = TextEditingController();
  final _folder = TextEditingController();

  /// BUG-602: what the field shows on a phone («This device / Movies»).
  final _folderShown = TextEditingController();
  final _host = TextEditingController();
  final _share = TextEditingController();
  final _subfolder = TextEditingController();
  final _url = TextEditingController();

  /// BUG-511: the playlist file picked on a phone; the field shows its name.
  String? _pickedPlaylist;
  final _user = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode(debugLabel: 'source-password');
  final _domain = TextEditingController();
  final _pin = TextEditingController();
  final _sshKey = TextEditingController();
  final _hostKey = TextEditingController();
  String _smbVersion = 'any';
  String _smbEncryption = 'auto';
  bool _signing = false;
  bool _scanIntoLibrary = true;
  bool _autoScan = true;
  bool _forgetPassword = false;

  /// Subsonic (NET-016): sign in with an OpenSubsonic API key (stored in
  /// place of the password, no user name).
  bool _apiKey = false;

  /// A new network source follows the user to the paired devices, password
  /// included (owner, 2026-12-16).
  SourceSyncMode _sync = SourceSyncMode.password;

  /// A source moved to «Личное» never syncs (ADR-0098/0099): no switch.
  bool _personal = false;

  /// Field errors are shown after the first submit.
  bool _submitted = false;
  bool _busy = false;
  SourceException? _error;

  /// The address that did not answer: pressed once more, it is added all
  /// the same (the server may be off now).
  String? _silent;
  String? _pickerError;
  bool _pickerBroken = false;

  /// The right to read files can be given in the system settings (BUG-469,
  /// BUG-470).
  bool _offerSettings = false;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final s = widget.initial;
    final d = widget.discovered;
    if (s != null) {
      _name.text = s.name;
      _user.text = s.username ?? '';
      _scanIntoLibrary = s.scanIntoLibrary;
      _autoScan = s.autoScan;
      _sync = s.sync;
      WidgetsBinding.instance.addPostFrameCallback((_) => _readPersonal(s.id));
      _smbVersion = s.smb.version;
      _smbEncryption = s.smb.encryption;
      _signing = s.smb.signingRequired;
      _domain.text = s.smb.domain ?? '';
      _pin.text = s.tlsPin ?? '';
      _hostKey.text = s.sshHostKey ?? '';
      switch (s.type) {
        case SourceType.smb:
          final p = splitSmb(s.address);
          _host.text = p?.host ?? '';
          _share.text = p?.share ?? '';
          _subfolder.text = p?.folder ?? '';
        case SourceType.webdav ||
            SourceType.sftp ||
            SourceType.ftp ||
            SourceType.nfs:
          _url.text = s.address;
        case SourceType.subsonic:
          _url.text = s.address;
          _apiKey = s.username == null && s.hasPassword;
        case SourceType.dlna:
          _url.text = s.address;
        case SourceType.playlist:
          final file = playlistDisplay(s.address);
          _url.text = PickedPlaylists.instance.shown(file);
          if (_url.text != file) _pickedPlaylist = file;
        default:
          _folder.text = _localPath(s.address);
      }
    } else if (d != null) {
      _name.text = d.name;
      // The core's URL is built from the IP address (NET-020); the host
      // name is the fallback.
      if (d.type == SourceType.smb) {
        _host.text = splitSmb(d.url ?? '')?.host ?? d.host;
      } else if (d.type == SourceType.webdav) {
        final port = d.port == null ? '' : ':${d.port}';
        final scheme = d.secure ? 'https' : 'http';
        _url.text = d.url ?? '$scheme://${d.host}$port${d.path ?? '/'}';
      } else if (d.type == SourceType.nfs) {
        // The export is announced as the path, when it is.
        final port = d.port == null || d.port == 2049 ? '' : ':${d.port}';
        _url.text = d.url ?? 'nfs://${d.host}$port${d.path ?? '/'}';
      } else if (d.type == SourceType.dlna) {
        // NET-018: the URL of the server's description, from the search.
        _url.text = d.url ?? '';
      }
    }
    for (final c in [_host, _share, _subfolder, _url, _folder]) {
      c.addListener(_changed);
    }
  }

  void _changed() => setState(() {});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _showFolder();
  }

  void _showFolder() => _folderShown.text = _folder.text.isEmpty
      ? ''
      : displayFilePath(context.l10n, _folder.text);

  /// BUG-602: nobody types a path on a phone; the system's window is the way
  /// to a folder there. Where that window does not open, the path is typed.
  bool get _picksFolder =>
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) &&
      !KDensity.of(context).isTv &&
      !_pickerBroken;

  /// The stable name of the server picked in «В этой сети» (BUG-004),
  /// while the address still points at the host it was found at.
  String? _lanNameFor(String address) {
    final d = widget.discovered;
    final name = d?.stableName;
    if (_editing || d == null || name == null || name.isEmpty) return null;
    final found = Uri.tryParse(d.url ?? '')?.host ?? d.host;
    final host = Uri.tryParse(address)?.host;
    return host != null && host.isNotEmpty && host == found ? name : null;
  }

  /// `file:///a/b` (how the core stores folders) as a native path.
  static String _localPath(String address) => displayLocalPath(address);

  @override
  void dispose() {
    for (final c in [
      _name,
      _folder,
      _folderShown,
      _host,
      _share,
      _subfolder,
      _url,
      _user,
      _password,
      _domain,
      _pin,
      _sshKey,
      _hostKey,
    ]) {
      c.dispose();
    }
    _passwordFocus.dispose();
    super.dispose();
  }

  /// The picked file, while the field still shows it.
  String? get _playlistFile {
    final file = _pickedPlaylist;
    return file != null && _url.text.trim() == p.basename(file) ? file : null;
  }

  AddressResult _address() => switch (widget.type) {
    SourceType.smb => smbAddress(
      host: _host.text,
      share: _share.text,
      folder: _subfolder.text,
    ),
    SourceType.webdav => webdavAddress(_url.text),
    SourceType.sftp => sftpAddress(_url.text),
    SourceType.ftp => ftpAddress(_url.text),
    SourceType.nfs => nfsAddress(_url.text),
    SourceType.subsonic => subsonicAddress(_url.text),
    SourceType.dlna => dlnaAddress(_url.text),
    SourceType.playlist => playlistAddress(_playlistFile ?? _url.text),
    _ => localAddress(_folder.text),
  };

  AddressResult? _pinResult() =>
      widget.type == SourceType.webdav || widget.type == SourceType.ftp
      ? tlsPin(_pin.text)
      : null;

  /// NET-005: NFS knows a user by number.
  bool get _badNfsUser =>
      widget.type == SourceType.nfs && !isNfsUser(_user.text);

  String? _fieldError(SourceFormError? e, Set<SourceFormError> mine) {
    if (!_submitted || e == null || !mine.contains(e)) return null;
    return sourceFormErrorText(context.l10n, e);
  }

  Future<void> _readPersonal(String sourceId) async {
    final personal = Services.read(context).personal;
    final id = int.tryParse(sourceId);
    if (personal == null || id == null) return;
    try {
      final c = await personal.sourceContent(id);
      if (mounted && c == SourceContent.personal) {
        setState(() => _personal = true);
      }
    } catch (_) {}
  }

  Future<void> _browse() async {
    final l = context.l10n;
    try {
      final dir = await FolderAccess.instance.pick(
        title: l.addSourcePickerTitle,
      );
      if (dir == null || !mounted) return;
      setState(() {
        _pickerError = null;
        _folder.text = dir;
        _showFolder();
      });
    } catch (e) {
      debugPrint('Folder picker: $e');
      if (!mounted) return;
      setState(() {
        _pickerBroken = true;
        _pickerError = l.addSourcePickerBroken;
      });
    }
  }

  /// NET-018: a playlist file on this device.
  Future<void> _pickPlaylist() async {
    final l = context.l10n;
    try {
      final picked = await FilePicker.pickFiles(
        dialogTitle: l.sourcesPlaylistPick,
        type: FileType.custom,
        allowedExtensions: const ['m3u', 'm3u8'],
      );
      final path = picked.firstOrNull?.path;
      if (path == null) return;
      final kept = await PickedPlaylists.instance.keep(path);
      if (!mounted) return;
      setState(() {
        _pickedPlaylist = kept;
        _url.text = PickedPlaylists.instance.shown(kept);
      });
    } catch (e) {
      debugPrint('Playlist picker: $e');
      if (mounted) {
        setState(() => _pickerError = l.addSourcePickerBroken);
      }
    }
  }

  /// UI-028: whether the SMB folder is picked from the server instead of
  /// typed as share and folder names.
  bool get _browseSmb =>
      widget.type == SourceType.smb &&
      Services.read(context).sourceManager.canBrowseSmb;

  /// Opens the server's folders with the form's login (or the stored
  /// password of the edited source) and fills share and folder.
  Future<void> _chooseSmbFolder() async {
    final host = parseSmbInput(_host.text).host;
    if (host.isEmpty) {
      setState(() => _submitted = true);
      return;
    }
    final editing = widget.initial;
    final typedPassword = _password.text;
    final place = await showSmbFolderPicker(
      context,
      login: SmbLogin(
        server: host,
        username: _user.text.trim(),
        password: typedPassword.isNotEmpty || editing == null || _forgetPassword
            ? typedPassword
            : null,
        sourceId: editing != null && typedPassword.isEmpty && !_forgetPassword
            ? editing.id
            : null,
        smb: SmbSettings(
          domain: _domain.text.trim().isEmpty ? null : _domain.text.trim(),
          version: _smbVersion,
          encryption: _smbEncryption,
          signingRequired: _signing,
        ),
      ),
      hintShare: _share.text.trim(),
      hintFolder: _subfolder.text.trim(),
    );
    if (place == null || !mounted) return;
    setState(() {
      _share.text = place.share;
      _subfolder.text = place.folder;
      _error = null;
    });
  }

  Future<void> _submit() async {
    setState(() {
      _submitted = true;
      _error = null;
    });
    final address = _address();
    if (address.error == SourceFormError.folderEmpty && _picksFolder) {
      return _browse();
    }
    final pin = _pinResult();
    if (address.error != null || pin?.error != null || _badNfsUser) return;
    final services = Services.read(context);
    final permissionError = context.l10n.addSourceErrorPermission;
    final someFilesError = context.l10n.addSourceErrorSomeFiles;
    setState(() => _busy = true);
    if (widget.type == SourceType.local) {
      final answer = await StorageAccess.instance.ask();
      if (!mounted) return;
      _offerSettings =
          answer == StorageAnswer.onlyInSettings ||
          answer == StorageAnswer.someFiles;
      if (answer != StorageAnswer.allowed) {
        setState(() {
          _busy = false;
          _pickerError = answer == StorageAnswer.someFiles
              ? someFilesError
              : permissionError;
        });
        return;
      }
      _pickerError = null;
    }
    final user = widget.type == SourceType.subsonic && _apiKey
        ? ''
        : _user.text.trim();
    final String? password;
    if (widget.type == SourceType.local || widget.type.openSource) {
      password = null;
    } else if (_editing) {
      password = _forgetPassword
          ? ''
          : (_password.text.isEmpty ? null : _password.text);
    } else {
      password = _password.text.isEmpty ? null : _password.text;
    }
    final draft = SourceDraft(
      type: widget.type,
      name: _name.text.trim().isNotEmpty
          ? _name.text.trim()
          : widget.type == SourceType.dlna
          ? (Uri.tryParse(address.address!)?.host ?? address.address!)
          : widget.type == SourceType.playlist
          ? suggestSourceName(playlistDisplay(address.address!))
                .replaceFirst(RegExp(r'\.m3u8?$', caseSensitive: false), '')
          : suggestSourceName(playlistDisplay(address.address!)),
      address: address.address!,
      username:
          widget.type == SourceType.local ||
              widget.type.openSource ||
              user.isEmpty
          ? null
          : user,
      password: password,
      smb: SmbSettings(
        domain: _domain.text.trim().isEmpty ? null : _domain.text.trim(),
        version: _smbVersion,
        encryption: _smbEncryption,
        signingRequired: _signing,
      ),
      tlsPin: pin?.address,
      // SFTP (NET-006): an empty key lets the next connect store a new one.
      sshHostKey: widget.type == SourceType.sftp ? _hostKey.text.trim() : null,
      sshPrivateKey:
          widget.type == SourceType.sftp && _sshKey.text.trim().isNotEmpty
          ? _sshKey.text
          : null,
      scanIntoLibrary: widget.type.indexable && _scanIntoLibrary,
      autoScan: _autoScan,
      sync:
          widget.type == SourceType.local || widget.type.openSource || _personal
          ? SourceSyncMode.off
          : _sync,
      lanName: _lanNameFor(address.address!),
    );
    try {
      // NET-016: a Subsonic server is checked before it is saved, so a
      // wrong password or address is told here, not later in the status.
      final subsonic = services.subsonic;
      if (widget.type == SourceType.subsonic &&
          subsonic != null &&
          password != null &&
          password.isNotEmpty) {
        await subsonic.probe(
          draft.address,
          username: draft.username,
          secret: password,
        );
      }
      final check =
          const {
            SourceType.smb,
            SourceType.webdav,
            SourceType.sftp,
            SourceType.ftp,
            SourceType.nfs,
          }.contains(widget.type) &&
          _silent != draft.address;
      final ManagedSource saved;
      if (_editing) {
        saved = await services.updateSource(
          widget.initial!.id,
          draft,
          check: check,
        );
      } else {
        saved = await services.createSource(draft, check: check);
      }
      if (mounted) Navigator.of(context).pop(saved);
    } on SourceException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e;
          _silent =
              e.code == SourceErrorCode.unreachable ||
                  e.code == SourceErrorCode.timedOut
              ? draft.address
              : null;
        });
        if (e.code == SourceErrorCode.authFailed) {
          selectRefusedPassword(context, _password, _passwordFocus);
        }
      }
    } catch (e) {
      // Never leave the form spinning (CORE-007): any other failure is
      // shown too.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = SourceException(SourceErrorCode.other, '$e');
        });
      }
    }
  }

  /// The options as they stand, for the closed row: what is sent to the
  /// other devices is never hidden without a word.
  String _optionsLine(AppLocalizations l, {required bool syncs}) {
    final line = _options(l, syncs: syncs);
    return line.isEmpty ? line : '${line[0].toUpperCase()}${line.substring(1)}';
  }

  String _options(AppLocalizations l, {required bool syncs}) => [
    if (widget.type.indexable)
      _scanIntoLibrary ? l.sourcesOptionInLibrary : l.sourcesOptionBrowseOnly,
    if (widget.type.indexable && _scanIntoLibrary && _autoScan)
      l.sourcesOptionAuto,
    if (syncs)
      switch (_sync) {
        SourceSyncMode.off => l.sourcesOptionHere,
        SourceSyncMode.settings => l.sourcesOptionSyncNoPassword,
        SourceSyncMode.password => l.sourcesOptionSync,
      },
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final address = _address();
    final addrError = address.error;
    final type = widget.type;
    final submitLabel = _editing
        ? l.commonSave
        : _silent != null && _silent == address.address
        ? l.sourcesFormAddAnyway
        : (type.indexable && _scanIntoLibrary
              ? l.addSourceSubmit
              : l.sourcesFormAdd);
    final secret =
        type != SourceType.local && type != SourceType.nfs && !type.openSource;
    // SYNC-010: network sources can follow the user to paired devices.
    // UI-034, ADR-0099: no content type here — personal media is a place
    // (the folder action in the source browser), and the core never syncs a
    // personal source.
    final syncs =
        type != SourceType.local &&
        !type.openSource &&
        !_personal &&
        Services.read(context).sourceManager.canSync;
    final options = _optionsLine(l, syncs: syncs);

    Widget pick(Key? key, String label, VoidCallback onPressed) =>
        d.isCompact(context)
        ? RowButton(
            key: key,
            icon: Icons.folder_open_rounded,
            label: label,
            filled: true,
            onPressed: _busy ? null : onPressed,
          )
        : KButton(
            key: key,
            icon: Icons.folder_open_rounded,
            label: label,
            onPressed: _busy ? null : onPressed,
          );

    return FormWindow(
      title: _editing ? l.sourcesEditTitle : sourceTypeLabel(l, type),
      lead: switch (type) {
        SourceType.dlna => l.sourcesDlnaNote,
        SourceType.playlist => l.sourcesPlaylistNote,
        _ => null,
      },
      onBack: widget.onBack,
      locked: _busy,
      main: FormAction(
        key: const ValueKey('source-submit'),
        icon: _editing ? Icons.check_rounded : Icons.add_rounded,
        label: submitLabel,
        busy: _busy,
        onPressed: _submit,
      ),
      children: [
        // BUG-448: an iPhone has no paths to type: the folder is chosen in
        // «Files» and named the way it is there.
        if (type == SourceType.local && FolderAccess.instance.byPickerOnly)
          _FolderRow(
            label: l.addSourceFolder,
            where: _folder.text.isEmpty
                ? l.sourcesSmbSetupFolderNone
                : displayFilePath(l, _folder.text),
            whereKey: const ValueKey('source-folder-name'),
            chooseKey: const ValueKey('source-folder-pick'),
            error:
                _pickerError ??
                _fieldError(addrError, {
                  SourceFormError.folderEmpty,
                  SourceFormError.folderNotAbsolute,
                }),
            onChoose: _busy ? null : _browse,
          )
        else if (type == SourceType.local)
          KField(
            fieldKey: const ValueKey('source-folder'),
            label: l.addSourceFolder,
            controller: _picksFolder ? _folderShown : _folder,
            enabled: !_busy,
            hint: _picksFolder ? l.addSourcePickerTitle : folderExample(),
            onTap: _picksFolder ? _browse : null,
            error:
                _pickerError ??
                _fieldError(addrError, {
                  SourceFormError.folderEmpty,
                  SourceFormError.folderNotAbsolute,
                }),
            onSubmitted: (_) => _submit(),
            trailing: pick(
              const ValueKey('source-folder-pick'),
              l.addSourceBrowse,
              _browse,
            ),
          ),
        if (type == SourceType.local && _offerSettings)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('source-open-settings'),
                icon: Icons.settings_rounded,
                label: l.addSourceOpenSettings,
                onPressed: _busy
                    ? null
                    : () => unawaited(StorageAccess.instance.openSettings()),
              ),
            ),
          ),
        if (type == SourceType.smb) ...[
          KField(
            fieldKey: const ValueKey('source-host'),
            label: l.sourcesFormHost,
            controller: _host,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            hint: l.sourcesFormHostHint,
            error: _fieldError(addrError, {
              SourceFormError.hostEmpty,
              SourceFormError.credentialsInAddress,
            }),
          ),
          if (_browseSmb)
            _FolderRow(
              label: l.sourcesSmbSetupFolderLabel,
              where: _share.text.trim().isEmpty
                  ? l.sourcesSmbSetupFolderNone
                  : [
                      _share.text.trim(),
                      ..._subfolder.text
                          .trim()
                          .split('/')
                          .where((s) => s.isNotEmpty),
                    ].join(' › '),
              whereKey: const ValueKey('source-smb-folder'),
              chooseKey: const ValueKey('source-choose-folder'),
              error: _fieldError(addrError, {SourceFormError.shareEmpty}),
              onChoose: _busy ? null : _chooseSmbFolder,
            )
          else
            ..._smbNameFields(l, addrError),
          if (address.address case final a?) FormNote(l.sourcesFormAddress(a)),
        ],
        if (type == SourceType.webdav ||
            type == SourceType.sftp ||
            type == SourceType.ftp ||
            type == SourceType.nfs ||
            type == SourceType.subsonic ||
            type.openSource)
          KField(
            fieldKey: const ValueKey('source-url'),
            label: type == SourceType.playlist
                ? l.sourcesPlaylistAddress
                : l.sourcesFormUrl,
            controller: _url,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            hint: switch (type) {
              SourceType.sftp => l.sourcesFormSftpUrlHint,
              SourceType.ftp => l.sourcesFormFtpUrlHint,
              SourceType.nfs => l.sourcesFormNfsUrlHint,
              SourceType.subsonic => l.sourcesSubsonicUrlHint,
              SourceType.dlna => l.sourcesDlnaUrlHint,
              SourceType.playlist => l.sourcesPlaylistHint,
              _ => l.sourcesFormUrlHint,
            },
            help: switch (type) {
              SourceType.sftp => l.sourcesFormSftpUrlHelper,
              SourceType.ftp => l.sourcesFormFtpUrlHelper,
              SourceType.nfs => l.sourcesFormNfsUrlHelper,
              _ => null,
            },
            error:
                _pickerError ??
                _fieldError(addrError, {
                  SourceFormError.urlEmpty,
                  SourceFormError.urlScheme,
                  SourceFormError.serverScheme,
                  SourceFormError.credentialsInAddress,
                  SourceFormError.playlistAddress,
                }),
            trailing: type == SourceType.playlist
                ? pick(
                    const ValueKey('source-playlist-pick'),
                    l.sourcesPlaylistPick,
                    _pickPlaylist,
                  )
                : null,
          ),
        if (type != SourceType.local &&
            !type.openSource &&
            !(type == SourceType.subsonic && _apiKey))
          KField(
            fieldKey: const ValueKey('source-user'),
            label: type == SourceType.nfs
                ? l.sourcesFormNfsUser
                : type == SourceType.subsonic
                ? l.sourcesSmbSetupUser
                : l.addSourceUsername,
            controller: _user,
            enabled: !_busy,
            textInputAction: secret ? TextInputAction.next : null,
            help: type == SourceType.nfs ? l.sourcesFormNfsUserHelper : null,
            error: type == SourceType.nfs
                ? _fieldError(_badNfsUser ? SourceFormError.nfsUser : null, {
                    SourceFormError.nfsUser,
                  })
                : null,
          ),
        if (secret) ...[
          KField(
            fieldKey: const ValueKey('source-password'),
            label: type == SourceType.subsonic && _apiKey
                ? l.sourcesSubsonicKeyField
                : type == SourceType.subsonic
                ? l.sourcesSmbSetupPassword
                : l.addSourcePassword,
            controller: _password,
            focusNode: _passwordFocus,
            secret: true,
            enabled: !_forgetPassword && !_busy,
            help: _editing && widget.initial!.hasPassword
                ? l.sourcesFormPasswordKeep
                : l.addSourcePasswordHelper,
            onSubmitted: (_) => _submit(),
          ),
          if (type == SourceType.subsonic)
            FormSwitch(
              key: const ValueKey('source-subsonic-api-key'),
              title: l.sourcesSubsonicApiKey,
              detail: l.sourcesSubsonicApiKeyHint,
              value: _apiKey,
              onChanged: (v) => setState(() => _apiKey = v),
            ),
          if (_editing && widget.initial!.hasPassword)
            FormSwitch(
              title: l.sourcesFormForgetPassword,
              value: _forgetPassword,
              onChanged: (v) => setState(() {
                _forgetPassword = v;
                // What was wrong with the old answer.
                _error = null;
              }),
            ),
        ],
        // What went wrong, beside the answers it is about.
        if (_error case final e?)
          FormTrouble(
            child: SourceErrorView(code: e.code, detail: e.detail),
          ),
        if (!type.indexable) FormNote(l.sourcesNotIndexable),
        if (type == SourceType.subsonic)
          FormNote(l.sourcesSubsonicNote, key: const ValueKey('subsonic-note')),
        FormMore(
          rowKey: const ValueKey('source-options'),
          title: l.sourcesMoreOptions,
          detail: options.isEmpty ? null : options,
          open: _editing,
          children: [
            KField(
              fieldKey: const ValueKey('source-name'),
              label: l.addSourceDisplayName,
              controller: _name,
              enabled: !_busy,
              gap: 10,
            ),
            if (type.indexable)
              FormSwitch(
                key: const ValueKey('source-scan-into-library'),
                title: l.sourcesFormScanIntoLibrary,
                value: _scanIntoLibrary,
                onChanged: (v) => setState(() => _scanIntoLibrary = v),
              ),
            // LIB-005 watcher: events for local folders, a timer for the
            // rest.
            if (type.indexable && _scanIntoLibrary)
              FormSwitch(
                key: const ValueKey('source-auto-scan'),
                title: l.sourcesFormAutoScan,
                value: _autoScan,
                onChanged: (v) => setState(() => _autoScan = v),
              ),
            if (syncs) ...[
              FormSwitch(
                key: const ValueKey('source-sync'),
                title: l.sourcesFormSync,
                detail: l.sourcesFormSyncHint,
                value: _sync != SourceSyncMode.off,
                onChanged: (v) => setState(
                  () =>
                      _sync = v ? SourceSyncMode.password : SourceSyncMode.off,
                ),
              ),
              if (_sync != SourceSyncMode.off)
                FormSwitch(
                  key: const ValueKey('source-sync-password'),
                  title: l.sourcesFormSyncPassword,
                  detail: l.sourcesFormSyncPasswordHint,
                  value: _sync == SourceSyncMode.password,
                  onChanged: (v) => setState(
                    () => _sync = v
                        ? SourceSyncMode.password
                        : SourceSyncMode.settings,
                  ),
                ),
            ],
          ],
        ),
        if (secret && type != SourceType.subsonic)
          FormMore(
            rowKey: const ValueKey('source-advanced'),
            title: l.sourcesFormAdvanced,
            detail: switch (type) {
              SourceType.smb => l.sourcesMoreSmb,
              SourceType.sftp => l.sourcesMoreSftp,
              _ => l.sourcesMorePin,
            },
            children: switch (type) {
              SourceType.smb => _smbAdvanced(l),
              SourceType.sftp => _sftpAdvanced(l),
              _ => _webdavAdvanced(l),
            },
          ),
      ],
    );
  }

  /// Share and folder typed by name: the plain form, or under "Advanced"
  /// when the folder can be picked from the server (UI-028).
  List<Widget> _smbNameFields(AppLocalizations l, SourceFormError? addrError) =>
      [
        KField(
          fieldKey: const ValueKey('source-share'),
          label: l.sourcesFormShare,
          controller: _share,
          enabled: !_busy,
          hint: l.sourcesFormShareHint,
          error: _fieldError(addrError, {SourceFormError.shareEmpty}),
        ),
        KField(
          fieldKey: const ValueKey('source-subfolder'),
          label: l.sourcesFormSubfolder,
          controller: _subfolder,
          enabled: !_busy,
          hint: l.sourcesFormSubfolderHint,
        ),
      ];

  List<Widget> _smbAdvanced(AppLocalizations l) => [
    if (_browseSmb) ..._smbNameFields(l, null),
    SmbAdvancedFields(
      domain: _domain,
      settings: SmbSettings(
        version: _smbVersion,
        encryption: _smbEncryption,
        signingRequired: _signing,
      ),
      onChanged: (s) => setState(() {
        _smbVersion = s.version;
        _smbEncryption = s.encryption;
        _signing = s.signingRequired;
      }),
    ),
  ];

  /// SFTP (NET-006): key login and the stored host key.
  List<Widget> _sftpAdvanced(AppLocalizations l) => [
    KField(
      fieldKey: const ValueKey('source-ssh-key'),
      label: l.sourcesFormSshKey,
      controller: _sshKey,
      minLines: 2,
      maxLines: 4,
      mono: true,
      help: l.sourcesFormSshKeyHelper,
    ),
    KField(
      fieldKey: const ValueKey('source-ssh-host-key'),
      label: l.sourcesFormSshHostKey,
      controller: _hostKey,
      mono: true,
      help: l.sourcesFormSshHostKeyHelper,
    ),
  ];

  List<Widget> _webdavAdvanced(AppLocalizations l) => [
    KField(
      fieldKey: const ValueKey('source-tls-pin'),
      label: l.sourcesFormTlsPin,
      controller: _pin,
      mono: true,
      onChanged: (_) => setState(() {}),
      help: l.sourcesFormTlsPinHelper,
      error: _fieldError(_pinResult()?.error, {SourceFormError.tlsPin}),
    ),
  ];
}

/// The chosen SMB folder; a press picks another (UI-028).
class _FolderRow extends StatelessWidget {
  const _FolderRow({
    required this.label,
    required this.where,
    required this.whereKey,
    required this.chooseKey,
    required this.onChoose,
    this.error,
  });

  final String label;
  final String where;
  final Key whereKey;
  final Key chooseKey;
  final VoidCallback? onChoose;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: theme.titleSmall),
          const SizedBox(height: 7),
          Row(
            children: [
              Icon(Icons.folder_outlined, color: KColors.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(where, key: whereKey, style: theme.bodyLarge),
              ),
              const SizedBox(width: 10),
              KButton(
                key: chooseKey,
                onPressed: onChoose,
                icon: Icons.folder_open_rounded,
                label: l.sourcesSmbSetupChooseFolder,
              ),
            ],
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: CalmErrorText(error!, style: rowDetailStyle(context)),
            ),
        ],
      ),
    );
  }
}
