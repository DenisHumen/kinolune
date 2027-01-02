// SPDX-License-Identifier: MPL-2.0
//
// The Sources screen (UI-005, DSN-054): a row for every source — its name,
// its state in words (or its last error with the way out of it), the posters
// of what lies in it, the ring while it is looked through. A press opens its
// files; rescan, check, speed test, details, edit and remove are in its menu.

import '../platform/picked_playlist.dart';
import '../widgets/local_pictures.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaAnimatedSize, PaCrescent, PaMotion;

import '../branding.dart';
import '../errors/error_view.dart';
import '../errors/friendly_errors.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../personal/source_content.dart' show SourceContentMark;
import '../platform/local_path.dart';
import '../platform/storage_access.dart';
import '../profiles/profile_flows.dart' show ensureSourcesAllowed;
import '../services/app_services.dart';
import '../sources/availability.dart';
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/availability_status.dart';
import '../widgets/secret_storage_text.dart' show secretFallbackWhy;
import '../widgets/format.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart' show Fingerprint;
import '../widgets/long_press_menu.dart';
import '../widgets/scan_status.dart';
import 'add_source_dialog.dart';
import 'drive_disc.dart' show DriveDiscRows;
import 'file_browser_screen.dart';
import 'onboarding_screen.dart' show FindSourcesButton;
import 'smb_setup.dart';
import '../widgets/k_overlays.dart';
import '../widgets/thing_row.dart';
import '../widgets/k_waiting.dart';
import '../widgets/k_window.dart';
import '../widgets/work_page.dart';

/// Whether [error] of a scan came before the server was asked anything: an
/// answer to a later check settles it (BUG-514, BUG-617).
bool _onTheWay(String error) => const {
  SourceErrorCode.unreachable,
  SourceErrorCode.timedOut,
  SourceErrorCode.hostKeyChanged,
  SourceErrorCode.certificateChanged,
  SourceErrorCode.certificateUnknown,
  SourceErrorCode.notEncrypted,
  SourceErrorCode.rsaDisabled,
}.contains(classifySourceMessage(error));

class SourcesScreen extends StatefulWidget {
  const SourcesScreen({super.key, this.checkOnOpen = true});

  /// Check every source when the screen opens (tests turn it off).
  final bool checkOnOpen;

  @override
  State<SourcesScreen> createState() => _SourcesScreenState();
}

class _SourcesScreenState extends State<SourcesScreen> {
  final Set<String> _checking = {};

  late bool _toCheck = widget.checkOnOpen;

  /// What Android lets the app read; it changes in the system settings
  /// (BUG-471).
  StorageAnswer _storage = StorageAnswer.allowed;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => unawaited(_checkStorage()),
    );
    unawaited(_checkStorage());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  static bool _needsStorage(ManagedSource s) =>
      s.type == SourceType.local &&
      StorageAccess.instance.needs(displayLocalPath(s.address));

  Future<void> _checkStorage() async {
    final now = await StorageAccess.instance.check();
    if (!mounted || now == _storage) return;
    setState(() => _storage = now);
    if (now != StorageAnswer.allowed) return;
    // The right is back: what was hidden returns to the library.
    final services = Services.read(context);
    for (final s in services.managedSources) {
      if (s.enabled && s.scanIntoLibrary && _needsStorage(s)) {
        unawaited(services.scan(sourceId: s.id));
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // UI-076: opened on the first screen: once the sources are known.
    if (_toCheck && Services.of(context).managedSourcesKnown) {
      _toCheck = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkAll());
    }
  }

  /// The new source comes into view: it stands last, below the screen when
  /// there are many, and may need an answer (BUG-508).
  Future<void> _add() async {
    final services = Services.read(context);
    final before = {for (final s in services.managedSources) s.id};
    await showAddSourceDialog(context);
    if (!mounted) return;
    final added = services.managedSources
        .where((s) => !before.contains(s.id))
        .firstOrNull;
    if (added == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _spots[added.id]?.currentContext;
      if (row == null || !row.mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          row,
          alignment: .4,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : KMotion.page,
        ),
      );
    });
  }

  /// Where the row of a source stands.
  final _spots = <String, GlobalKey>{};

  Future<void> _checkAll() async {
    if (!mounted) return;
    final services = Services.read(context);
    await services.refreshSources();
    await Future.wait([
      for (final s in services.managedSources)
        if (s.enabled) _check(s.id, quiet: true),
    ]);
  }

  /// Checks a source; the result shows in its status.
  Future<void> _check(String id, {bool quiet = false}) async {
    final services = Services.read(context);
    final failed = services.sessionScans[id]?.error;
    setState(() => _checking.add(id));
    try {
      final now = await services.checkSource(id);
      // BUG-617: the way is free again, and the scan never got through it.
      if (failed != null && _onTheWay(failed) && now.online == true) {
        unawaited(services.scan(sourceId: id));
      }
      if (quiet || !mounted) return;
      final s = services.managedSource(id);
      if (s != null && s.status.online == true) {
        final l = context.l10n;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(l.sourcesCheckOk(l.placeName(s.name)))),
        );
      }
    } on SourceException catch (e) {
      if (!quiet && mounted) _showError(e);
    } finally {
      if (mounted) setState(() => _checking.remove(id));
    }
  }

  void _showError(SourceException e) => _showSourceError(context, e);

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final manager = services.sourceManager;
    final d = KDensity.of(context);
    final l = context.l10n;
    final sources = services.shownManagedSources;
    final secretWarning = manager.secretWarning;
    final listError = services.managedSourcesError;
    final compact = d.isCompact(context);
    Widget add({bool lens = false}) => KButton(
      key: const ValueKey('sources-add'),
      label: compact && !lens ? l.sourcesFoundAdd : l.addSourceTitle,
      icon: Icons.add_rounded,
      // On a TV white is the focus only.
      primary: !d.isTv,
      lens: lens,
      autofocus: d.isTv && sources.isEmpty,
      onPressed: () => unawaited(_add()),
    );
    if (services.leaveDemo != null) {
      return WorkPage(
        title: l.sourcesTitle,
        measure: 860,
        slivers: [
          SliverToBoxAdapter(
            child: WorkEmpty(
              picture: const PaCrescent(size: 132),
              title: l.demoOwnTitle,
              message: l.demoOwnText,
              action: KButton(
                key: const ValueKey('sources-leave-demo'),
                label: l.demoLeave,
                icon: Icons.logout_rounded,
                primary: !d.isTv,
                lens: true,
                autofocus: d.isTv,
                onPressed: services.leaveDemo,
              ),
            ),
          ),
        ],
      );
    }
    // UI-042: what was found on the network, with a one-tap «Добавить».
    const find = FindSourcesButton(
      key: ValueKey('sources-find'),
      primary: false,
    );
    return WorkPage(
      title: l.sourcesTitle,
      measure: 860,
      actions: sources.isEmpty ? const [] : [if (!compact) find, add()],
      slivers: [
        SliverList.list(
          children: [
            if (manager.reduced)
              WorkNotice(
                icon: Icons.info_outline_rounded,
                text: l.sourcesReducedBanner(kAppName),
              ),
            // BUG-013: plain words and the fix; the core's own message
            // (D-Bus, paths) only under «Подробнее».
            if (secretWarning != null)
              WorkNotice(
                key: const ValueKey('sources-secret-warning'),
                icon: Icons.lock_outline_rounded,
                text: l.sourcesSecretFallback(
                  secretFallbackWhy(l, services.secretStorage.fallbackKind),
                  kAppName,
                ),
                child: secretWarning.isEmpty
                    ? null
                    : ErrorDetails(details: secretWarning),
              ),
            if (listError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                child: SourceErrorView(
                  code: listError is SourceException
                      ? listError.code
                      : SourceErrorCode.other,
                  detail: listError is SourceException
                      ? listError.detail
                      : '$listError',
                  fix: ErrorFix.retry,
                  onFix: () => unawaited(services.refreshSources()),
                ),
              ),
            // PLAY-020: «Диск в приводе» is a source while the disc is in.
            const DriveDiscRows(margin: EdgeInsets.only(bottom: 14)),
            // UI-053: sync through a source that is down waits.
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: SyncPausedPlate(),
            ),
            if (sources.isEmpty && !services.managedSourcesKnown)
              const WorkWaiting(key: ValueKey('sources-waits'), rows: 3)
            else if (sources.isEmpty)
              WorkEmpty(
                picture: const PaCrescent(size: 132),
                title: l.sourcesPlaceWhere,
                message: l.sourcesEmpty,
                action: Column(
                  children: [add(lens: true), const SizedBox(height: 14), find],
                ),
              )
            else
              SourceHoldings(
                sources: sources,
                builder: (context, holds) => FocusTraversalGroup(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, s) in sources.indexed)
                        KeyedSubtree(
                          key: _spots[s.id] ??= GlobalKey(),
                          child: _SourceCard(
                            key: ValueKey('source-card-${s.id}'),
                            source: s,
                            holds: holds(s),
                            first: i == 0,
                            checking: _checking.contains(s.id),
                            storage: _needsStorage(s)
                                ? _storage
                                : StorageAnswer.allowed,
                            onCheck: () => _check(s.id),
                            onError: _showError,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (sources.isNotEmpty && compact)
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 18, 12, 0),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: find,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// What of the library lies in a source: how many films and shows, and the
/// posters of the newest of them, films first.
/// [nothing]: the scan saw no file to play there at all.
typedef SourceHolds = ({
  int films,
  int shows,
  List<LibraryItem> posters,
  bool nothing,
});

/// How many posters a row shows at most.
const kSourcePosters = 6;

/// A list of the library sorted into the sources, once per change of it: the
/// page is built anew with every step of a scan, the library is not.
@visibleForTesting
class SourceShare {
  SourceShare(
    List<LibraryItem> all,
    Map<String, String> roots, {
    Map<String, SourceContents>? held,
  }) {
    if (held != null) {
      final items = {for (final i in all) i.id: i};
      for (final id in roots.keys) {
        for (final title in held[id]?.titles ?? const <String>{}) {
          if (items[title] case final i?) _take(id, i);
        }
      }
      return;
    }
    final under = {
      for (final MapEntry(key: id, value: root) in roots.entries)
        if (root.isNotEmpty) id: _plain(root),
    };
    for (final i in all) {
      final path = _plain(i.filePath);
      for (final MapEntry(key: id, value: root) in under.entries) {
        if (!path.startsWith(root) ||
            path.length > root.length && path[root.length] != '/') {
          continue;
        }
        _take(id, i);
      }
    }
  }

  void _take(String id, LibraryItem i) {
    _count[id] = (_count[id] ?? 0) + 1;
    // A picture next to the file is looked for when the row is drawn, not
    // for the whole library (UI-076).
    if (i.posterFolder != null || (i.storedPosterUrl ?? '').isNotEmpty) {
      _keep(_newest[id] ??= [], i);
    }
  }

  final _count = <String, int>{};
  final _newest = <String, List<LibraryItem>>{};

  int count(String id) => _count[id] ?? 0;
  List<LibraryItem> newest(String id) => _newest[id] ?? const [];

  static String _plain(String s) {
    final t = s.contains(r'\') ? s.replaceAll(r'\', '/') : s;
    return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
  }

  static final _never = DateTime(0);

  /// Puts [i] in its place among the few newest.
  static void _keep(List<LibraryItem> newest, LibraryItem i) {
    final at = i.addedAt ?? _never;
    var k = newest.length;
    while (k > 0 && (newest[k - 1].addedAt ?? _never).isBefore(at)) {
      k--;
    }
    if (k >= kSourcePosters) return;
    newest.insert(k, i);
    if (newest.length > kSourcePosters) newest.removeLast();
  }
}

/// Reads the library once for all sources and follows it: while a scan runs
/// the posters arrive in the rows one by one.
class SourceHoldings extends StatefulWidget {
  const SourceHoldings({
    super.key,
    required this.sources,
    required this.builder,
  });

  final List<ManagedSource> sources;
  final Widget Function(
    BuildContext context,
    SourceHolds Function(ManagedSource source) holds,
  )
  builder;

  @override
  State<SourceHoldings> createState() => _SourceHoldingsState();
}

class _SourceHoldingsState extends State<SourceHoldings> {
  StreamSubscription<List<LibraryItem>>? _filmsSub, _showsSub;
  List<LibraryItem> _films = const [], _shows = const [];

  /// Sorted for [_roots]; null: not yet.
  SourceShare? _ofFilms, _ofShows;

  Map<String, String> _roots = const {};

  /// What the library says each source holds; null: it does not say, and an
  /// item belongs to the source its file is in.
  Map<String, SourceContents>? _held;
  LibraryHoldings? _holdings;
  bool _asking = false, _askAgain = false;

  /// Asks again; while an answer is on its way, once after it.
  Future<void> _ask() async {
    final holdings = _holdings;
    if (holdings == null) return;
    if (_asking) {
      _askAgain = true;
      return;
    }
    _asking = true;
    try {
      do {
        _askAgain = false;
        final held = await holdings.sourceHoldings();
        if (!mounted) return;
        _asking = _askAgain;
        setState(() {
          _held = held;
          _ofFilms = _ofShows = null;
        });
      } while (_askAgain);
    } on Object {
      // The rows keep what they show.
    } finally {
      _asking = false;
    }
  }

  static List<Object?> _scansOf(List<ManagedSource> sources) => [
    for (final s in sources) ...[s.id, s.status.lastScanFinishedAt],
  ];

  @override
  void initState() {
    super.initState();
    _roots = _rootsOf(widget.sources);
    _holdings = libraryHoldingsOf(Services.read(context).library);
    unawaited(_ask());
    final library = Services.read(context).library;
    _filmsSub = library.movies().listen((l) {
      if (!mounted) return;
      setState(() {
        _films = l;
        _ofFilms = null;
      });
      unawaited(_ask());
    });
    _showsSub = library.shows().listen((l) {
      if (!mounted) return;
      setState(() {
        _shows = l;
        _ofShows = null;
      });
      unawaited(_ask());
    });
  }

  @override
  void didUpdateWidget(SourceHoldings old) {
    super.didUpdateWidget(old);
    if (!listEquals(_scansOf(widget.sources), _scansOf(old.sources))) {
      unawaited(_ask());
    }
    final roots = _rootsOf(widget.sources);
    if (mapEquals(roots, _roots)) return;
    _roots = roots;
    _ofFilms = _ofShows = null;
  }

  @override
  void dispose() {
    unawaited(_filmsSub?.cancel());
    unawaited(_showsSub?.cancel());
    super.dispose();
  }

  static Map<String, String> _rootsOf(List<ManagedSource> sources) => {
    for (final s in sources)
      s.id: s.type == SourceType.local
          ? displayLocalPath(s.address)
          : s.address,
  };

  @override
  Widget build(BuildContext context) {
    final films = _ofFilms ??= SourceShare(_films, _roots, held: _held);
    final shows = _ofShows ??= SourceShare(_shows, _roots, held: _held);
    return widget.builder(
      context,
      (s) => (
        films: films.count(s.id),
        shows: shows.count(s.id),
        posters: [
          ...films.newest(s.id),
          ...shows.newest(s.id),
        ].take(kSourcePosters).toList(),
        nothing: !_asking && _held?[s.id]?.files == 0,
      ),
    );
  }
}

enum _Online { online, offline, noAccess, unknown, checking, scanning }

enum _SourceAction { rescan, check, speed, details, edit, remove }

/// A source: its name, its state in words, what it holds as a strip of its
/// posters. A press opens its files, everything else is in the menu.
class _SourceCard extends StatelessWidget {
  const _SourceCard({
    super.key,
    required this.source,
    required this.holds,
    required this.first,
    required this.checking,
    required this.storage,
    required this.onCheck,
    required this.onError,
  });

  final ManagedSource source;
  final SourceHolds holds;

  /// Where the remote starts.
  final bool first;
  final bool checking;

  /// What the system lets the app read of this folder.
  final StorageAnswer storage;
  final VoidCallback onCheck;
  final void Function(SourceException e) onError;

  _Online _online(AppServices services) {
    if (services.scanning && services.scanningSources.contains(source.id)) {
      return _Online.scanning;
    }
    if (checking) return _Online.checking;
    return switch (source.status.online) {
      true => _Online.online,
      false => _Online.offline,
      null => _Online.unknown,
    };
  }

  /// BUG-514: the scan could not reach the source, and it has answered since:
  /// «Online» with «did not answer in time» under it says two things.
  bool _answeredSince(({DateTime at, String? error}) scan) {
    final checked = source.status.checkedAt;
    final error = scan.error;
    return error != null &&
        source.status.online == true &&
        checked != null &&
        checked.isAfter(scan.at) &&
        _onTheWay(error);
  }

  static DateTime? _lastScan(AppServices services, ManagedSource s) =>
      [s.status.lastScanFinishedAt, services.sessionScans[s.id]?.at]
          .whereType<DateTime>()
          .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final manager = services.sourceManager;
    final d = KDensity.of(context);
    final l = context.l10n;
    final online = _online(services);
    final scanning = online == _Online.scanning;
    final session = services.sessionScans[source.id];
    final lastScan = _lastScan(services, source);
    final p = scanning ? services.scanProgress : null;
    // Files come in: the trouble of the time before is over (BUG-508).
    final reading = p != null && p.filesFound > 0 && p.error == null;
    final rawError = reading
        ? null
        : source.status.currentError ??
              (session != null &&
                      session.at == lastScan &&
                      !_answeredSince(session)
                  ? services.scanErrorOf(source.id)
                  : null);
    bool pickFolder(String error) =>
        source.type == SourceType.smb &&
        manager.canBrowseSmb &&
        const {
          SourceErrorCode.shareNotFound,
          SourceErrorCode.pathNotFound,
          SourceErrorCode.notADirectory,
        }.contains(classifySourceMessage(error));

    final what = [
      if (holds.films > 0) l.sourcesHoldsFilms(holds.films),
      if (holds.shows > 0) l.sourcesHoldsShows(holds.shows),
    ].join(', ');
    final nothing =
        holds.nothing &&
        // Nobody could look (BUG-508).
        rawError == null &&
        // Nor while the own server has not let this device in (BUG-717).
        services.sessionScans[source.id]?.error == null &&
        !scanning &&
        lastScan != null &&
        source.scanIntoLibrary &&
        source.type.indexable;
    // BUG-616: three folders called «media» looked like one and the same.
    final twin = sourceTwinPlace(l, source, services.managedSources);
    final about = p != null
        ? scanStatusText(l, p)
        : [
            if (what.isNotEmpty)
              what
            else if (!source.type.indexable || !source.scanIntoLibrary)
              l.sourcesBrowseOnly
            else if (lastScan == null)
              l.sourcesNeverScanned
            else if (nothing)
              l.sourcesHoldsNothing
            else
              sourceTypeLabel(l, source.type),
            ?twin,
          ].join(' · ');
    final posters = holds.posters
        // One looked for next to the file and not there leaves no hole.
        .where((i) => (posterOf(context, i) ?? '').isNotEmpty)
        .take(d.isCompact(context) ? kSourcePosters : 5)
        .toList();
    final compact = d.isCompact(context);

    // NET-024: the core's monitor keeps the status fresh between checks and
    // scans.
    final row = ListenableBuilder(
      listenable: services.availability,
      builder: (context, _) {
        final monitor = services.availability.ofSource(source.id);
        // The folder itself is there, so the monitor sees nothing wrong.
        final state = storage == StorageAnswer.allowed
            ? _withMonitor(online, monitor, rawError)
            : _Online.noAccess;
        return ThingRow(
          key: ValueKey('source-browse-${source.id}'),
          autofocus: d.isTv && first,
          semanticLabel: '${l.placeName(source.name)}, ${l.browserBrowse}',
          picture: ThingPicture(
            sign: SourceTypeIcon(source.type),
            busy: scanning || checking,
            progress: p == null ? null : scanFraction(p),
          ),
          title: l.placeName(source.name),
          below: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 3),
              _StateLine(
                state: state,
                about: about,
                scanning: scanning,
                local: source.type == SourceType.local,
                since: switch (monitor?.since) {
                  final t?
                      when monitor!.status == Availability.noAccess ||
                          monitor.status == Availability.unavailable =>
                    availabilityTime(context, t, services.clock()),
                  _ => null,
                },
              ),
              // UI-034: personal media (and music) is marked.
              SourceContentMark(sourceId: source.id),
              if (compact && posters.isNotEmpty) ...[
                const SizedBox(height: 10),
                _PosterStrip(posters, height: 54),
              ],
            ],
          ),
          trailing: compact || posters.isEmpty
              ? null
              : _PosterStrip(posters, height: d.isTv ? 56 : 52),
          onTap: () => openFileBrowser(context, source),
          onMenu: (at) => _menu(context, origin: at),
          actions: [
            Builder(
              builder: (context) => RowButton(
                key: ValueKey('source-more-${source.id}'),
                label: l.commonMore,
                icon: Icons.more_horiz_rounded,
                onPressed: () => _menu(context, anchor: _boxOf(context)),
              ),
            ),
          ],
        );
      },
    );

    final trouble = <Widget>[
      // UI-053: the row says «Недоступен с 14:05», here is why, and one
      // action while the monitor sees it down (a scan error has its own
      // block below).
      if (storage != StorageAnswer.allowed) ...[
        Padding(
          padding: const EdgeInsets.only(top: 3, bottom: 10),
          child: Text(
            storage == StorageAnswer.someFiles
                ? l.addSourceErrorSomeFiles
                : l.addSourceErrorPermission,
            style: rowDetailStyle(context)
                ?.copyWith(color: KColors.textPrimary),
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: KButton(
              key: ValueKey('source-open-settings-${source.id}'),
              icon: Icons.settings_rounded,
              label: l.addSourceOpenSettings,
              onPressed: () => unawaited(StorageAccess.instance.openSettings()),
            ),
          ),
        ),
      ] else if (nothing && online == _Online.online) ...[
        // BUG-476: connected, and no film in sight: most often the address
        // names another folder.
        Padding(
          padding: const EdgeInsets.only(top: 3, bottom: 10),
          child: Text(
            // BUG-512: neither a list nor a server is a folder.
            source.type == SourceType.playlist
                ? l.sourcesHoldsNothingPlaylistHint
                : _serverOfItsOwn
                ? l.sourcesHoldsNothingServerHint
                : l.sourcesHoldsNothingHint,
            style: rowDetailStyle(context),
          ),
        ),
        if (source.type != SourceType.playlist && !_serverOfItsOwn)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: KButton(
                key: ValueKey('source-other-folder-${source.id}'),
                icon: Icons.folder_open_rounded,
                label: l.sourcesSmbSetupChooseFolder,
                onPressed: () => unawaited(
                  source.type == SourceType.smb && manager.canBrowseSmb
                      ? _fixFolder(context)
                      : runErrorFix(
                          context,
                          ErrorFix.editSource,
                          source: source,
                        ),
                ),
              ),
            ),
          ),
      ] else if (rawError == null)
        ListenableBuilder(
          listenable: services.availability,
          builder: (context, _) {
            final t = services.availability.ofSource(source.id);
            if (t == null ||
                checking ||
                !(t.status == Availability.noAccess ||
                    t.status == Availability.unavailable)) {
              return const SizedBox.shrink();
            }
            return AvailabilityTrouble(
              key: ValueKey('availability-row-${t.id}'),
              target: t,
            );
          },
        )
      else ...[
        SourceErrorView(
          code: classifySourceMessage(rawError),
          // BUG-508: a wrong address is no moved folder and no lost drive.
          text:
              classifySourceMessage(rawError) == SourceErrorCode.pathNotFound &&
                  const {
                    SourceType.webdav,
                    SourceType.sftp,
                    SourceType.ftp,
                    SourceType.nfs,
                    SourceType.dlna,
                    SourceType.playlist,
                  }.contains(source.type)
              ? l.sourcesErrorNoSuchAddress
              : null,
          detail: rawError,
          fixKey: ValueKey(
            pickFolder(rawError)
                ? 'source-fix-folder-${source.id}'
                : 'source-fix-${source.id}',
          ),
          // UI-028: a wrong share or folder is fixed by picking it. UI-044:
          // anything else has its one «Исправить».
          fixLabel: pickFolder(rawError)
              ? l.sourcesSmbSetupChooseFolder
              : switch (classifySourceMessage(rawError)) {
                  SourceErrorCode.certificateChanged ||
                  SourceErrorCode.hostKeyChanged => l.sourcesConnectAgain,
                  SourceErrorCode.signedOut ||
                  SourceErrorCode.serverOld => l.sourcesJellyfinSignIn,
                  SourceErrorCode.certificateUnknown when _canPin(services) =>
                    l.sourcesCheckCertificate,
                  SourceErrorCode.notEncrypted when _https =>
                    l.sourcesConnectPlain,
                  _ => null,
                },
          fixIcon: pickFolder(rawError)
              ? null
              : switch (classifySourceMessage(rawError)) {
                  SourceErrorCode.certificateUnknown =>
                    Icons.verified_user_outlined,
                  SourceErrorCode.notEncrypted => Icons.no_encryption_outlined,
                  SourceErrorCode.signedOut ||
                  SourceErrorCode.serverOld => Icons.login_rounded,
                  _ => Icons.link_rounded,
                },
          onFix: pickFolder(rawError)
              ? () => _fixFolder(context)
              : switch (classifySourceMessage(rawError)) {
                  SourceErrorCode.certificateUnknown when _canPin(services) =>
                    () => _trust(context),
                  SourceErrorCode.hostKeyChanged => () => _newHostKey(context),
                  SourceErrorCode.notEncrypted when _https => () => _change(
                    context,
                    draftOf(
                      source,
                      address: source.address.replaceFirst('https:', 'http:'),
                    ),
                  ),
                  final code => () => runErrorFix(
                    context,
                    sourceErrorFix(code),
                    source: source,
                    retry: () async => onCheck(),
                  ),
                },
        ),
      ],
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 6 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row,
          Padding(
            padding: EdgeInsets.fromLTRB(
              ThingPicture.heightOf(context) + (d.isTv ? 30 : 26),
              0,
              12,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: trouble,
            ),
          ),
        ],
      ),
    );
  }

  static Rect? _boxOf(BuildContext context) {
    final box = context.findRenderObject();
    return box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
  }

  /// The menu of the source (UI-063): rescan, check, speed test, details,
  /// edit, remove.
  Future<void> _menu(
    BuildContext context, {
    Offset? origin,
    Rect? anchor,
  }) async {
    final services = Services.read(context);
    final manager = services.sourceManager;
    final l = context.l10n;
    final chosen = await showLongPressMenu<_SourceAction>(
      context,
      label: l.placeName(source.name),
      origin: origin,
      anchor: anchor ?? (origin == null ? null : origin & Size.zero),
      sectionTitles: [l.placeName(source.name)],
      sections: [
        [
          if (source.type.indexable && source.scanIntoLibrary)
            LongPressMenuAction(
              value: _SourceAction.rescan,
              key: const ValueKey('source-menu-rescan'),
              icon: Icons.sync,
              label: l.sourcesRescan,
              // During a scan of another source it waits for its turn.
              enabled: !services.scanningSources.contains(source.id),
            ),
          LongPressMenuAction(
            value: _SourceAction.check,
            key: const ValueKey('source-menu-check'),
            icon: Icons.network_check,
            label: l.sourcesCheck,
            enabled: !checking,
          ),
          if (manager.canSpeedTest)
            LongPressMenuAction(
              value: _SourceAction.speed,
              key: const ValueKey('source-menu-speed'),
              icon: Icons.speed,
              label: l.sourcesSpeedTest,
            ),
        ],
        [
          LongPressMenuAction(
            value: _SourceAction.details,
            key: const ValueKey('source-menu-details'),
            icon: Icons.info_outline_rounded,
            label: l.sourcesDetails,
          ),
          if (manager.canEdit)
            LongPressMenuAction(
              value: _SourceAction.edit,
              key: const ValueKey('source-menu-edit'),
              icon: Icons.edit_outlined,
              label: l.sourcesEdit,
            ),
          LongPressMenuAction(
            value: _SourceAction.remove,
            key: const ValueKey('source-menu-remove'),
            icon: Icons.delete_outline,
            label: l.settingsRemove,
            destructive: true,
          ),
        ],
      ],
    );
    if (chosen == null || !context.mounted) return;
    switch (chosen) {
      case _SourceAction.rescan:
        rescanSource(context, source.id);
      case _SourceAction.check:
        onCheck();
      case _SourceAction.speed:
        await _speedTest(context);
      case _SourceAction.details:
        await showKDialog<void>(
          context: context,
          builder: (_) => _SourceFacts(source: source),
        );
      case _SourceAction.edit:
        await showEditSourceDialog(context, source);
      case _SourceAction.remove:
        await askRemoveSource(context, source);
    }
  }

  /// Opens the server's folders (with the stored password), starting where
  /// the core finds the source's current address, and saves the pick.
  bool get _https => source.address.startsWith('https:');

  /// Whether the certificate of the server can be read and shown.
  bool _canPin(AppServices services) =>
      services.nextcloud != null && source.type == SourceType.webdav && _https;

  /// Shows the certificate a server made itself and keeps it as the right
  /// one on a yes (BUG-475).
  Future<void> _trust(BuildContext context) async {
    final link = Services.read(context).nextcloud;
    if (link == null) return;
    final String fingerprint;
    try {
      fingerprint = await link.fingerprint(source.address);
    } on SourceException catch (e) {
      onError(e);
      return;
    }
    if (!context.mounted) return;
    final l = context.l10n;
    final yes = await showKDialog<bool>(
      context: context,
      builder: (context) => KWindow(
        title: source.name,
        message: l.nextcloudUntrusted,
        actions: [
          KButton(
            key: const ValueKey('source-trust-cancel'),
            autofocus: KDensity.of(context).isTv,
            label: l.commonCancel,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          KButton(
            key: const ValueKey('source-trust'),
            label: l.nextcloudTrust,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
        child: Fingerprint(
          fingerprint,
          textKey: const ValueKey('source-trust-fingerprint'),
        ),
      ),
    );
    if (yes != true || !context.mounted) return;
    await _change(context, draftOf(source, tlsPin: fingerprint));
  }

  /// Forgets the key of a server that was set up anew, on a yes; the next
  /// connection remembers the new one (BUG-477).
  Future<void> _newHostKey(BuildContext context) async {
    final l = context.l10n;
    final yes = await confirmDestructive(
      context,
      title: l.sourcesHostKeyAgainTitle,
      message: l.sourcesHostKeyAgainText,
      confirmLabel: l.sourcesConnectAgain,
      confirmKey: const ValueKey('source-host-key-again'),
      cancelKey: const ValueKey('source-host-key-cancel'),
    );
    if (!yes || !context.mounted) return;
    await _change(context, draftOf(source, sshHostKey: ''));
  }

  Future<void> _change(BuildContext context, SourceDraft draft) async {
    final services = Services.read(context);
    if (!await ensureSourcesAllowed(context)) return;
    try {
      await services.updateSource(source.id, draft);
      await services.checkSource(source.id);
    } on SourceException catch (e) {
      onError(e);
    }
  }

  /// A server with a library of its own: there is no folder to pick on it.
  bool get _serverOfItsOwn =>
      source.type.mediaServer ||
      source.type.plexServer ||
      source.type.ownServer ||
      source.type.musicServer ||
      source.type == SourceType.dlna;

  Future<void> _fixFolder(BuildContext context) async {
    final services = Services.read(context);
    final parts = splitSmb(source.address);
    if (parts == null) return;
    final place = await showSmbFolderPicker(
      context,
      login: SmbLogin(server: parts.host, sourceId: source.id, smb: source.smb),
      hintShare: parts.share,
      hintFolder: parts.folder,
    );
    if (place == null) return;
    final address =
        'smb://${parts.host}/${place.share}' // l10n-ignore
        '${place.folder.isEmpty ? '' : '/${place.folder}'}';
    try {
      final m = source;
      await services.updateSource(
        m.id,
        SourceDraft(
          type: m.type,
          name: m.name,
          address: address,
          username: m.username,
          smb: m.smb,
          scanIntoLibrary: m.scanIntoLibrary,
          autoScan: m.autoScan,
          sync: m.sync,
        ),
      );
      await services.checkSource(m.id);
    } on SourceException catch (e) {
      onError(e);
    }
  }

  Future<void> _speedTest(BuildContext context) => showKDialog<void>(
    context: context,
    builder: (_) => SpeedTestDialog(source: source),
  );
}

/// The chip state with the availability monitor's status (NET-024): a
/// running check or scan wins; "no access" has its own words (UI-053).
_Online _withMonitor(
  _Online state,
  TargetAvailability? monitor,
  String? error,
) {
  if (state == _Online.checking || state == _Online.scanning) return state;
  // BUG-477: the server answers, but does not let Kinolune in. The monitor
  // finds that out only at its next look.
  if (error != null &&
      const {
        SourceErrorCode.authFailed,
        SourceErrorCode.permissionDenied,
        SourceErrorCode.hostKeyChanged,
        SourceErrorCode.certificateChanged,
        SourceErrorCode.certificateUnknown,
        SourceErrorCode.notEncrypted,
        SourceErrorCode.signedOut,
        SourceErrorCode.serverOld,
      }.contains(classifySourceMessage(error))) {
    return _Online.noAccess;
  }
  return switch (monitor?.status) {
    Availability.available || Availability.slow => _Online.online,
    Availability.unavailable => _Online.offline,
    Availability.noAccess => _Online.noAccess,
    Availability.noNetwork => _Online.unknown,
    Availability.unknown || null => state,
  };
}

/// The state of a source in words, and what is in it.
class _StateLine extends StatelessWidget {
  const _StateLine({
    required this.state,
    required this.about,
    required this.scanning,
    required this.local,
    this.since,
  });

  /// A folder of this device: it is there, not «online».
  final bool local;
  final _Online state;
  final String about;
  final bool scanning;

  /// «14:05»: it cannot be used from then on.
  final String? since;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final (word, color) = switch (state) {
      _Online.online => (
        local ? l.sourcesStatusHere : l.sourcesStatusOnline,
        KColors.statusOk,
      ),
      _Online.offline => (l.sourcesStatusOffline, KColors.statusProblem),
      _Online.noAccess => (l.sourcesStatusNoAccess, KColors.statusProblem),
      _Online.unknown => (l.sourcesStatusUnknown, KColors.textTertiary),
      _Online.checking => (l.sourcesStatusChecking, null),
      _Online.scanning => (l.settingsScanning, null),
    };
    final down = state == _Online.offline || state == _Online.noAccess;
    final said = down && since != null
        ? l.sourcesStateSince(word, since!)
        : word;
    final ink = RowInk.of(context);
    final style = rowDetailStyle(context)
        ?.copyWith(color: ink ?? KColors.textSecondary);
    return Text.rich(
      TextSpan(
        children: [
          if (color != null)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(end: 7),
                child: Icon(Icons.circle, size: 8, color: color),
              ),
            ),
          // While it is looked through the words say what is done now.
          if (!scanning) TextSpan(text: said),
          if (about.isNotEmpty)
            TextSpan(text: scanning ? about : '  ·  $about'),
        ],
      ),
      key: scanning ? const ValueKey('scan-step') : null,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}

/// The newest posters of a source, going out into the dark: how much more
/// there is the words say.
class _PosterStrip extends StatelessWidget {
  const _PosterStrip(this.items, {required this.height});

  final List<LibraryItem> items;
  final double height;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, item) in items.indexed)
          Flexible(
            child: Padding(
              padding: EdgeInsetsDirectional.only(start: i == 0 ? 0 : 6),
              child: AnimatedOpacity(
                key: ValueKey('source-poster-${item.id}'),
                opacity: 1 - .16 * i,
                duration: PaMotion.of(context).duration(KMotion.crossfadeArt),
                child: ThingPicture(
                  url: posterOf(context, item),
                  seed: item.id,
                  aspect: 2 / 3,
                  size: height,
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// Everything known of a source, for the one who asks.
class _SourceFacts extends StatelessWidget {
  const _SourceFacts({required this.source});

  final ManagedSource source;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final st = source.status;
    final lastScan = _SourceCard._lastScan(services, source);
    final facts = <(String, String)>[
      (l.sourcesFactKind, sourceTypeLabel(l, source.type)),
      (
        l.sourcesFactWhere,
        source.type == SourceType.local
            ? displayFilePath(l, displayLocalPath(source.address))
            : PickedPlaylists.instance.shown(
                playlistDisplay(sourceDisplayAddress(source)),
              ),
      ),
      if (source.username case final u?) (l.sourcesFactUser, u),
      (
        l.sourcesFactScan,
        lastScan == null
            ? l.sourcesNeverScanned
            : formatAgo(l, lastScan, now: services.clock()),
      ),
      if (st.speedBytesPerSec != null && st.latencyMs != null)
        (
          l.sourcesFactSpeed,
          l.sourcesSpeedLine(
            formatSpeed(l, st.speedBytesPerSec!),
            _latency(l, st.latencyMs!),
          ),
        ),
      (
        l.sourcesFactLibrary,
        !source.type.indexable
            ? l.sourcesNotIndexable
            : !source.scanIntoLibrary
            ? l.sourcesBrowseOnly
            : source.autoScan && !services.sourceManager.reduced
            ? l.sourcesAutoScanOn
            : l.sourcesOptionInLibrary,
      ),
      if (source.type != SourceType.local && !source.type.openSource)
        (
          l.sourcesFactDevices,
          switch (source.sync) {
            SourceSyncMode.off => l.sourcesOptionHere,
            SourceSyncMode.settings => l.sourcesSyncedSettings,
            SourceSyncMode.password => l.sourcesSyncedWithPassword,
          },
        ),
    ];
    return KWindow(
      key: const ValueKey('source-details'),
      title: l.placeName(source.name),
      maxWidth: 520,
      actions: [
        KButton(
          autofocus: KDensity.of(context).isTv,
          label: l.sourcesClose,
          onPressed: () => Navigator.pop(context),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (name, value) in facts)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: MergeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: rowDetailStyle(context)),
                    SelectableText(value, style: theme.bodyLarge),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Runs a speed test and shows the result in plain words.
class SpeedTestDialog extends StatefulWidget {
  const SpeedTestDialog({super.key, required this.source});

  final ManagedSource source;

  @override
  State<SpeedTestDialog> createState() => _SpeedTestDialogState();
}

class _SpeedTestDialogState extends State<SpeedTestDialog> {
  SpeedResult? _result;
  SourceException? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    final services = Services.read(context);
    try {
      final r = await services.speedTest(widget.source.id);
      if (mounted) setState(() => _result = r);
    } on SourceException catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final r = _result;
    final e = _error;
    final Widget body;
    if (e != null) {
      body = SourceErrorView(code: e.code, detail: e.detail);
    } else if (r == null) {
      body = Row(
        children: [
          const KWaiting(size: 32),
          const SizedBox(width: 14),
          Expanded(child: Text(l.sourcesSpeedRunning, style: theme.bodyLarge)),
        ],
      );
    } else {
      final speed = r.bytesPerSec;
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (speed != null)
            Text(
              l.sourcesSpeedRead(formatSpeed(l, speed)),
              style: theme.titleLarge,
            ),
          const SizedBox(height: 4),
          Text(
            l.sourcesSpeedResponse(_latency(l, r.latencyMs)),
            style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
          ),
          if (speed == null || speed < slowFor4kBytesPerSec)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                speed == null ? l.sourcesSpeedNoFile : l.sourcesSpeedSlow,
                style: theme.bodyMedium,
              ),
            ),
          if (speed != null && r.file != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                l.sourcesSpeedFile(r.file!),
                style: rowDetailStyle(context),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      );
    }
    return KWindow(
      title: l.sourcesSpeedResultTitle(l.placeName(widget.source.name)),
      actions: [
        KButton(
          autofocus: KDensity.of(context).isTv,
          label: l.sourcesClose,
          onPressed: () => Navigator.pop(context),
        ),
      ],
      child: PaAnimatedSize(
        duration: PaMotion.of(context).normal,
        alignment: Alignment.topCenter,
        child: body,
      ),
    );
  }
}

void _showSourceError(BuildContext context, SourceException e) =>
    showKDialog<void>(
      context: context,
      builder: (c) => KWindow(
        title: c.l10n.sourcesCheckFailed,
        actions: [
          KButton(
            autofocus: KDensity.of(c).isTv,
            label: c.l10n.sourcesClose,
            onPressed: () => Navigator.pop(c),
          ),
        ],
        child: SourceErrorView(code: e.code, detail: e.detail),
      ),
    );

/// Scans source [id] now, or after the scan that runs, and says so then.
void rescanSource(BuildContext context, String id) {
  final services = Services.read(context);
  if (services.scanning) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.l10n.sourcesScanQueued)));
  }
  unawaited(services.scan(sourceId: id));
}

/// Asks whether to remove [source] and removes it.
Future<void> askRemoveSource(BuildContext context, ManagedSource source) async {
  final l = context.l10n;
  final services = Services.read(context);
  final ok = await confirmDestructive(
    context,
    title: l.settingsRemoveSourceTitle,
    message: [
      // The one of two with the same name that goes (BUG-817).
      l.settingsRemoveSourceBody(
        [
          l.placeName(source.name),
          ?sourceTwinPlace(l, source, services.managedSources),
        ].join(' · '),
      ),
      // BUG-234: only network sources have downloads.
      if (source.type != SourceType.local) l.sourcesRemoveDownloads,
      // A synced source goes from every device of the family.
      if (source.sync != SourceSyncMode.off && services.sync.paired)
        l.sourcesRemoveEverywhere,
    ].join('\n\n'),
    confirmLabel: l.settingsRemove,
  );
  if (!ok) return;
  try {
    await services.deleteSource(source.id);
  } on SourceException catch (e) {
    if (context.mounted) _showSourceError(context, e);
  }
}

/// A server on this very device answers in less than one: not «0 мс».
String _latency(AppLocalizations l, int ms) =>
    ms < 1 ? '<${l.sourcesLatencyMs(1)}' : l.sourcesLatencyMs(ms);
