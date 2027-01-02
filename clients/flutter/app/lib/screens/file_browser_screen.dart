// SPDX-License-Identifier: MPL-2.0
//
// The file browser (UI-006, 01 §2.1): the second path to content. A source
// → its folders → a file → the same Detail page as from the library
// (movie, show at the episode's season) or, for a file the library has not
// recognized, straight to the player. Sort and "folders first" are saved
// per source (`folder:<id>` view, LIB-009); "file names" shows the names
// on disk instead of the recognized titles. Breadcrumbs jump up; Back (the
// remote's too) and Backspace go up one folder before leaving the screen.
// UI-034 (ADR-0099): a folder — or, at the root, the whole source — moves
// to «Личное» and back ("Перенести в Личное" / "Вернуть в медиатеку");
// moved before the first scan, its files are never recognized.
// LIB-025: a folder says what the core found in it («Мои видео»,
// «Аудиокниги»…) and has «Это не то»: one tap gives its files the other
// kind of their medium, and the folder remembers it; «Вернуть» undoes it.
// UI-035: a source that can be written gets «Файлы» — the file view of
// the current folder (upload, folders, move, trash).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../errors/friendly_errors.dart';
import '../files/file_list.dart';
import '../files/files_screen.dart' show openFiles;
import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../notices/notice_room.dart';
import '../library/library_queries.dart';
import '../personal/personal_screen.dart'
    show moveFolderToPersonal, returnFolderToLibrary;
import '../personal/source_content.dart' show PersonalPlaces;
import '../services/app_services.dart';
import '../services/preferences.dart';
import '../sources/source_browser.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/local_pictures.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import 'away_offer.dart' show reachOwnServer;
import 'detail_sections.dart' show formatSize;
import '../widgets/undo_snack.dart' show kUndoSnackDuration;
import 'music/music_pages.dart' show showTrackMenu;
import 'own_videos.dart' show contentKindsOf;
import 'playback.dart' show playLooseFile, playTracks, showUnplayable;
import 'routes.dart';
import 'search_start.dart' show searchCardMenu;
import '../widgets/thing_row.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/work_page.dart';

/// View key of the sort and "folders first" of [sourceId] (LIB-009).
String browserView(String sourceId) => 'folder:$sourceId';

/// Sort fields of the browser's menu, with the direction picked first.
const _sortDefaults = <SortField, bool>{
  SortField.title: false,
  SortField.added: true,
  SortField.duration: false,
};

/// Opens the file browser of [source] in the current navigator.
Future<void> openFileBrowser(BuildContext context, ManagedSource source) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FileBrowserScreen(source: source),
      ),
    );

class FileBrowserScreen extends StatefulWidget {
  const FileBrowserScreen({
    super.key,
    required this.source,
    this.dir = '',
    @visibleForTesting this.browser,
  });

  final ManagedSource source;

  /// Lists the folders instead of the source's own browser.
  final SourceBrowser? browser;

  /// Folder to start in, relative to the source root.
  final String dir;

  @override
  State<FileBrowserScreen> createState() => _FileBrowserScreenState();
}

class _FileBrowserScreenState extends State<FileBrowserScreen>
    with NoticeRoomPage {
  late AppServices _services;
  late SourceBrowser _browser;
  bool _started = false;

  late String _dir = widget.dir;
  LibrarySort _sort = const LibrarySort();
  bool _foldersFirst = true;
  bool _fileNames = false;

  BrowseListing? _listing;
  Object? _error;
  int _generation = 0;
  final Map<String, LibraryItem> _items = {};
  final Map<String, LibraryItem> _shows = {};

  final _focus = FocusNode(debugLabel: 'file-browser');

  /// The folder «Back» came out of: a remote is on it, not on the first row of
  /// hundreds (BUG-831).
  String? _cameFrom;
  final _cameRow = FocusNode(debugLabel: 'file-browser-back');

  /// Another folder than before is being read.
  bool _moved = false;

  /// Where each folder was left, for «Back»; another folder is read from its
  /// top.
  final _offsets = <String, double>{};

  /// What the rows scroll in; null before there are any.
  ScrollPosition? get _page {
    ScrollPosition? found;
    void visit(Element e) {
      if (found != null) return;
      if (e case StatefulElement(:final ScrollableState state)
          when state.position.axis == Axis.vertical) {
        found = state.position;
        return;
      }
      e.visitChildElements(visit);
    }

    _focus.context?.visitChildElements(visit);
    return found;
  }

  /// A folder is on the page: to its place, and on a TV the remote to a row
  /// of it, the one of [index] or the first.
  void _toPlace(int index) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final page = mounted ? _page : null;
        if (page == null || !page.hasContentDimensions) return;
        final to = (_cameFrom == null ? 0.0 : _offsets[_dir] ?? 0.0).clamp(
          page.minScrollExtent,
          page.maxScrollExtent,
        );
        if (page.pixels != to) page.jumpTo(to);
        if (KDensity.of(context).isTv) _toRowOf(index);
      })
      ..scheduleFrame();
  }

  void _toRowOf(int index, [int looks = 4]) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted) return;
        if (_cameRow.context != null) return _cameRow.requestFocus();
        final page = _page;
        final rows = [
          for (final n in _focus.traversalDescendants)
            if (n.context?.findAncestorWidgetOfExactType<_EntryRow>() != null)
              n,
        ]..sort((a, b) => a.rect.top.compareTo(b.rect.top));
        if (rows.isEmpty || page == null) return;
        // A folder just opened; or that row is gone, or out of reach.
        if (index < 0 || looks == 0) return rows.first.requestFocus();
        // Below what is built: the rows are about as tall as each other.
        final step = rows.length < 2
            ? rows.first.rect.height
            : (rows.last.rect.top - rows.first.rect.top) / (rows.length - 1);
        page.jumpTo(
          (step * index).clamp(page.minScrollExtent, page.maxScrollExtent),
        );
        _toRowOf(index, looks - 1);
      })
      ..scheduleFrame();
  }

  /// LIB-025: what the subfolders of [_dir] hold, by path.
  Map<String, FolderContent> _kinds = const {};

  /// UI-034: which folders of this source are personal media.
  PersonalPlaces _places = const PersonalPlaces();
  StreamSubscription<void>? _personalSub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _services = Services.of(context);
    if (_started) return;
    _started = true;
    _browser =
        widget.browser ??
        SourceBrowser.of(_services.library, _services.sourceManager);
    unawaited(_loadPrefs());
    _personalSub = _services.personal?.changes.listen((_) => _readPlaces());
    unawaited(_readPlaces());
    unawaited(_readWritable());
  }

  /// UI-035: whether the source can be written (the «Файлы» pill).
  bool _writable = false;

  Future<void> _readWritable() async {
    final id = int.tryParse(widget.source.id);
    final files = _services.filesControl;
    if (id == null || files == null) return;
    final w = await files.writable(id);
    if (mounted && w != _writable) setState(() => _writable = w);
  }

  @override
  void dispose() {
    _personalSub?.cancel();
    _focus.dispose();
    _cameRow.dispose();
    super.dispose();
  }

  Future<void> _readPlaces() async {
    final personal = _services.personal;
    if (personal == null) return;
    try {
      final places = await PersonalPlaces.read(personal, widget.source.id);
      if (mounted) setState(() => _places = places);
    } catch (e) {
      debugPrint('Personal folders of ${widget.source.id} not read: $e');
    }
  }

  /// Personal media works on the core's sources (numeric ids).
  bool get _canMovePlaces =>
      _services.personal != null && int.tryParse(widget.source.id) != null;

  Future<void> _toPersonal(String folder) async {
    if (await moveFolderToPersonal(context, widget.source.id, folder)) {
      await _readPlaces();
    }
  }

  Future<void> _backToLibrary(String folder) async {
    await returnFolderToLibrary(
      context,
      widget.source.id,
      folder,
      libraryId: _places.libraryOf(folder),
    );
    await _readPlaces();
  }

  Future<void> _loadPrefs() async {
    final view = browserView(widget.source.id);
    ViewPrefs prefs;
    try {
      prefs = await _services.queries.viewPrefs(view);
    } catch (_) {
      prefs = ViewPrefs(view);
    }
    final names = await _services.preferences.read(
      Preferences.browserShowFileNames,
    );
    if (!mounted) return;
    setState(() {
      _sort = _sortDefaults.containsKey(prefs.sort.field)
          ? prefs.sort
          : const LibrarySort();
      _foldersFirst = prefs.foldersFirst;
      _fileNames = names == 'true';
    });
    await _load();
  }

  Future<void> _savePrefs() async {
    try {
      await _services.queries.setViewPrefs(
        ViewPrefs(
          browserView(widget.source.id),
          sort: _sort,
          foldersFirst: _foldersFirst,
        ),
      );
    } catch (e) {
      debugPrint('File browser prefs not saved: $e');
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _listing = null;
      _error = null;
    });
    try {
      await for (final listing in _browser.listings(widget.source, _dir)) {
        await _resolveItems(listing.entries);
        final kinds = await _readKinds();
        if (!mounted || generation != _generation) return;
        setState(() {
          _listing = listing;
          _kinds = kinds;
        });
        // The row that had focus may be gone with the old folder: keep keys
        // (Backspace) working. On TV the new first row autofocuses.
        if (!KDensity.of(context).isTv && !_focus.hasFocus) {
          _focus.requestFocus();
        }
        if (_moved) {
          _moved = false;
          _toPlace(_shownEntries().indexWhere((e) => e.relPath == _cameFrom));
        }
      }
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() => _error = e);
    }
    if (_error != null || _listing?.liveError != null) await _away();
  }

  /// SRV-029: the folder is of the own server and the person is not at home:
  /// said once for this page, after what went wrong is on it.
  Future<void> _away() async {
    if (_awayAsked || widget.source.type != SourceType.kinolune) return;
    _awayAsked = true;
    final generation = _generation;
    var told = false;
    final went = await reachOwnServer(
      context,
      widget.source,
      answered: () => told = true,
    );
    // «Повторить» found a way: read the folder again.
    if (told && went && mounted && generation == _generation) await _load();
  }

  bool _awayAsked = false;

  /// LIB-025: what the subfolders hold; nothing without the core.
  Future<Map<String, FolderContent>> _readKinds() async {
    final kinds = contentKindsOf(context);
    final id = int.tryParse(widget.source.id);
    if (kinds == null || id == null) return const {};
    try {
      return await kinds.folderKinds(id, _dir);
    } catch (e) {
      debugPrint('Folder kinds of ${widget.source.id} not read: $e');
      return const {};
    }
  }

  /// «Это не то» on [folder]; the snackbar offers to undo it.
  Future<void> _notThis(String folder, {bool undo = false}) async {
    final kinds = contentKindsOf(context);
    final id = int.tryParse(widget.source.id);
    if (kinds == null || id == null) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final kind = await kinds.notThis(id, folder);
    final read = await _readKinds();
    if (!mounted) return;
    setState(() => _kinds = read);
    if (kind == null || undo) return;
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          l.browserNotThisDone(contentKindLabel(l, kind)),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        // BUG-178: with an action Flutter keeps it until it is pressed.
        persist: false,
        duration: kUndoSnackDuration,
        action: SnackBarAction(
          label: l.browserNotThisUndo,
          onPressed: () => unawaited(_notThis(folder, undo: true)),
        ),
      ),
    );
  }

  /// Library items of the recognized files, and the shows of episodes.
  Future<void> _resolveItems(List<BrowseEntry> entries) async {
    final library = _services.library;
    final ids = {
      for (final e in entries)
        if (e.itemId case final id? when !_items.containsKey(id)) id,
    };
    for (final item in await Future.wait(ids.map(library.item))) {
      if (item != null) _items[item.id] = item;
    }
    final shows = {
      for (final id in ids)
        if (_items[id]?.showId case final s? when !_shows.containsKey(s)) s,
    };
    for (final show in await Future.wait(shows.map(library.item))) {
      if (show != null) _shows[show.id] = show;
    }
  }

  void _go(String dir) {
    if (dir == _dir) return;
    _offsets[_dir] = _page?.pixels ?? 0;
    _cameFrom = null;
    _moved = true;
    setState(() => _dir = dir);
    unawaited(_load());
  }

  /// Up one folder; false at the root.
  bool _up() {
    if (_dir.isEmpty) return false;
    final i = _dir.lastIndexOf('/');
    final from = _dir;
    _go(i < 0 ? '' : _dir.substring(0, i));
    _cameFrom = from;
    return true;
  }

  void _setSort(LibrarySort s) {
    setState(() => _sort = s);
    unawaited(_savePrefs());
  }

  void _setFoldersFirst(bool v) {
    setState(() => _foldersFirst = v);
    unawaited(_savePrefs());
  }

  void _setFileNames(bool v) {
    setState(() => _fileNames = v);
    unawaited(
      _services.preferences.write(
        Preferences.browserShowFileNames,
        v ? 'true' : null,
      ),
    );
  }

  LibraryItem? _itemOf(BrowseEntry e) => _items[e.itemId];

  /// What the row says: the recognized title, or the file name.
  String _label(AppLocalizations l, BrowseEntry e) {
    final item = _itemOf(e);
    if (_fileNames || item == null) return e.name;
    return switch (item.kind) {
      ItemKind.movie when item.year != null => '${item.title} (${item.year})',
      ItemKind.episode => [
        ?_shows[item.showId]?.title,
        episodeCode(l, item),
        item.title,
      ].join(' · '),
      _ => item.title,
    };
  }

  Future<void> _open(BrowseEntry e) async {
    if (e.isFolder) {
      _go(e.relPath);
      return;
    }
    // The same pages as from the library: the movie, or the episode's show
    // at its season (routes.dart).
    final item = _itemOf(e);
    if (item != null) {
      switch (item.kind) {
        case ItemKind.track:
          playTracks(context, [item], 0);
        case ItemKind.episode:
          openItem(context, item, show: _shows[item.showId]);
        case _:
          openItem(context, item);
      }
      return;
    }
    if (e.isDiscImage) return showUnplayable(context, Unplayable.discImage);
    final uri = _browser.fileUri(widget.source, e.relPath);
    if (uri == null) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(context.l10n.browserCannotPlay)));
      return;
    }
    final request = PlayRequest(
      uri: uri,
      title: e.name,
      durationMs: e.durationMs,
    );
    await playLooseFile(
      context,
      request,
      audio: e.mediaType == MediaType.audio,
    );
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.backspace && _up()) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// How the list is shown: what it is sorted by, and two switches. One menu
  /// (DSN-054): three pills in a row spoke louder than the files.
  Future<void> _viewMenu(Rect? anchor) async {
    final l = context.l10n;
    final action = await showLongPressMenu<Object>(
      context,
      label: l.browserView,
      anchor: anchor,
      sectionTitles: [l.browserSortBy, l.browserView],
      sections: [
        [
          for (final f in _sortDefaults.keys)
            LongPressMenuAction(
              key: ValueKey('browser-sort-${f.name}'),
              value: f,
              icon: _sort.descending
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
              label: _capital(_sortLabel(l, f)),
              selected: f == _sort.field,
            ),
        ],
        [
          LongPressMenuAction(
            key: const ValueKey('browser-folders-first'),
            value: 'folders',
            icon: Icons.check_rounded,
            label: l.browserFoldersFirst,
            selected: _foldersFirst,
          ),
          LongPressMenuAction(
            key: const ValueKey('browser-file-names'),
            value: 'names',
            icon: Icons.check_rounded,
            label: l.browserShowFileNames,
            selected: _fileNames,
          ),
        ],
      ],
    );
    if (!mounted) return;
    switch (action) {
      // The chosen one once more turns the order round.
      case final SortField f:
        _setSort(
          f == _sort.field
              ? LibrarySort(field: f, descending: !_sort.descending)
              : LibrarySort(field: f, descending: _sortDefaults[f]!),
        );
      case 'folders':
        _setFoldersFirst(!_foldersFirst);
      case 'names':
        _setFileNames(!_fileNames);
    }
  }

  /// The menu of a recognized file, as in the library.
  Future<void> _itemMenu(LibraryItem item, Offset at) async {
    final library = _services.library;
    if (item.kind == ItemKind.track) {
      await showTrackMenu(
        context,
        libraryMusic(library),
        MusicTrack.fromItem(item),
        position: at,
      );
    } else {
      await searchCardMenu(context, item, at);
    }
    final now = await library.item(item.id);
    if (!mounted) return;
    if (now != null) {
      setState(() => _items[item.id] = now);
    } else if (_items.remove(item.id) != null) {
      await _load();
    }
  }

  /// What can be done with a folder (LIB-025, UI-034).
  Future<void> _folderMenu(
    BrowseEntry e, {
    required bool personal,
    required bool notThis,
    required bool place,
    Offset? origin,
    Rect? anchor,
  }) async {
    final l = context.l10n;
    final action = await showLongPressMenu<String>(
      context,
      label: e.name,
      sectionTitles: [e.name],
      origin: origin,
      anchor: anchor ?? (origin == null ? null : origin & Size.zero),
      sections: [
        [
          if (notThis)
            LongPressMenuAction(
              key: ValueKey('browser-folder-not-this-${e.relPath}'),
              value: 'not-this',
              icon: Icons.swap_horiz_rounded,
              label: l.browserNotThis,
            ),
          if (place)
            LongPressMenuAction(
              key: ValueKey(
                personal
                    ? 'browser-folder-back-${e.relPath}'
                    : 'browser-folder-to-personal-${e.relPath}',
              ),
              value: 'place',
              icon: personal ? Icons.undo_rounded : Icons.lock_outline_rounded,
              label: personal
                  ? l.browserFolderBackToLibrary
                  : l.browserFolderToPersonal,
            ),
        ],
      ],
    );
    switch (action) {
      case 'not-this':
        await _notThis(e.relPath);
      case 'place':
        await (personal ? _backToLibrary(e.relPath) : _toPersonal(e.relPath));
    }
  }

  /// UI-034: the whole source to «Личное» and back, at its root.
  Future<void> _sourceMenu(Rect? anchor) async {
    final l = context.l10n;
    final back = _places.wholeSource;
    final ok = await showLongPressMenu<bool>(
      context,
      label: context.l10n.placeName(widget.source.name),
      anchor: anchor,
      sections: [
        [
          LongPressMenuAction(
            key: ValueKey(
              back ? 'browser-source-back' : 'browser-source-to-personal',
            ),
            value: true,
            icon: back ? Icons.undo_rounded : Icons.lock_outline_rounded,
            label: back
                ? l.browserSourceBackToLibrary
                : l.browserSourceToPersonal,
          ),
        ],
      ],
    );
    if (ok != true) return;
    await (back ? _backToLibrary('') : _toPersonal(''));
  }

  static String _capital(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  static String _sortLabel(AppLocalizations l, SortField f) => switch (f) {
    SortField.added => l.browserSortDate,
    SortField.duration => l.browserSortDuration,
    _ => l.browserSortName,
  };

  /// The rows as they stand on the page.
  List<BrowseEntry> _shownEntries() => switch (_listing) {
    null => const [],
    final listing => sortBrowseEntries(
      listing.entries,
      sort: _sort,
      foldersFirst: _foldersFirst,
      labelOf: (e) => _label(context.l10n, e),
    ),
  };

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final compact = d.isCompact(context);
    final listing = _listing;
    final entries = _shownEntries();
    final liveError = listing?.liveError;
    final error = _error;
    // Stills where the folder has any: the names stand under each other.
    final wide = entries.any((e) => _pictureOf(context, _itemOf(e)) != null);
    // A column nobody fills is not there.
    final lengths = entries.any((e) => !e.isFolder && (e.durationMs ?? 0) > 0);
    final sizes = entries.any(
      (e) => e.isFolder ? e.fileCount != null : (e.sizeBytes ?? 0) > 0,
    );
    final steps = pathSteps(context.l10n.placeName(widget.source.name), _dir);
    void files() => openFiles(
      context,
      sourceId: int.parse(widget.source.id),
      sourceName: context.l10n.placeName(widget.source.name),
      dir: _dir,
    );
    final Widget body;
    if (error != null) {
      body = SliverToBoxAdapter(
        child: WorkFailed(
          key: const ValueKey('browser-error'),
          text: l.browserError,
          detail: error is SourceException
              ? sourceErrorText(l, error.code)
              : errorTextOf(l, error),
          action: KButton(
            autofocus: d.isTv,
            icon: Icons.refresh_rounded,
            label: l.filesRetry,
            onPressed: _load,
          ),
        ),
      );
    } else if (listing == null) {
      body = const SliverToBoxAdapter(child: WorkWaiting());
    } else if (entries.isEmpty) {
      body = SliverToBoxAdapter(
        child: WorkEmpty(
          key: const ValueKey('browser-empty'),
          icon: Icons.folder_open_rounded,
          title: l.browserEmpty,
        ),
      );
    } else {
      body = SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (context, i) {
          final e = entries[i];
          final personal = e.isFolder && _places.libraryOf(e.relPath) != null;
          final kind = e.isFolder ? _kinds[e.relPath] : null;
          final notThis = kind != null && !personal;
          // UI-034: a folder's own action; inside a personal source every
          // folder is already there.
          final place = e.isFolder && _canMovePlaces && !_places.wholeSource;
          final item = e.isFolder ? null : _itemOf(e);
          return _EntryRow(
            key: ValueKey('browser-entry-${e.relPath}'),
            entry: e,
            kind: kind,
            item: _itemOf(e),
            label: _label(l, e),
            fileNames: _fileNames,
            wide: wide,
            lengths: lengths,
            sizes: sizes,
            autofocus: i == 0 && d.isTv && _cameFrom == null,
            focusNode: e.relPath == _cameFrom ? _cameRow : null,
            onTap: () => _open(e),
            personal: personal,
            onMenu: notThis || place
                ? ({origin, anchor}) => _folderMenu(
                    e,
                    personal: personal,
                    notThis: notThis,
                    place: place,
                    origin: origin,
                    anchor: anchor,
                  )
                : null,
            onItemMenu: item == null ? null : (at) => _itemMenu(item, at),
          );
        },
      );
    }
    return PopScope(
      canPop: _dir.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _up();
      },
      child: Focus(
        focusNode: _focus,
        // TV: the first row takes focus instead (it autofocuses).
        autofocus: !d.isTv,
        // A remote has nothing to do on the page as a whole.
        canRequestFocus: !d.isTv,
        skipTraversal: d.isTv,
        onKeyEvent: _onKey,
        child: WorkPage(
          scrollKey: const ValueKey('browser-scroll'),
          room: noticeRoom,
          backKey: const ValueKey('browser-back'),
          backLabel: _dir.isEmpty ? null : l.browserUp,
          title: steps.last.name,
          under: Semantics(
            label: l.browserPath,
            container: true,
            child: PathLine<Object>(
              key: const ValueKey('browser-breadcrumbs'),
              steps: steps,
              sign: SourceTypeIcon(widget.source.type),
              keyOf: (p) => ValueKey('browser-crumb-$p'),
              onGo: _go,
            ),
          ),
          actions: [
            Builder(
              builder: (context) {
                final icon = _sort.descending
                    ? Icons.arrow_downward_rounded
                    : Icons.arrow_upward_rounded;
                final label = l.librarySort(_sortLabel(l, _sort.field));
                void open() => _viewMenu(boxOf(context));
                return compact
                    ? RowButton(
                        key: const ValueKey('browser-sort'),
                        icon: Icons.swap_vert_rounded,
                        label: label,
                        filled: true,
                        onPressed: open,
                      )
                    : KButton(
                        key: const ValueKey('browser-sort'),
                        icon: icon,
                        label: label,
                        onPressed: open,
                      );
              },
            ),
            if (_writable)
              compact
                  ? RowButton(
                      key: const ValueKey('browser-files'),
                      icon: Icons.drive_folder_upload_outlined,
                      label: l.browserManage,
                      filled: true,
                      onPressed: files,
                    )
                  : KButton(
                      key: const ValueKey('browser-files'),
                      icon: Icons.drive_folder_upload_outlined,
                      label: l.browserManage,
                      onPressed: files,
                    ),
            if (_canMovePlaces && _dir.isEmpty)
              Builder(
                builder: (context) => RowButton(
                  key: const ValueKey('browser-more'),
                  icon: Icons.more_horiz_rounded,
                  label: l.commonMore,
                  filled: true,
                  onPressed: () => _sourceMenu(boxOf(context)),
                ),
              ),
          ],
          slivers: [
            if (liveError != null)
              SliverToBoxAdapter(
                child: WorkNotice(
                  key: const ValueKey('browser-offline'),
                  icon: Icons.cloud_off_outlined,
                  text: l.browserOffline,
                  detail: sourceErrorText(l, liveError.code),
                ),
              ),
            body,
          ],
        ),
      ),
    );
  }

  /// A still of the episode, a frame of the film.
  static String? _pictureOf(BuildContext context, LibraryItem? i) =>
      switch (i?.kind) {
        ItemKind.movie || ItemKind.episode => switch (i!.backdropUrl ??
            posterOf(context, i)) {
          final u? when u.isNotEmpty => u,
          _ => null,
        },
        _ => null,
      };
}

/// The name of a content kind in the browser and its snackbars.
String contentKindLabel(AppLocalizations l, ContentKind k) => switch (k) {
  ContentKind.video => l.browserKindVideo,
  ContentKind.ownVideo => l.browserKindOwnVideo,
  ContentKind.music => l.browserKindMusic,
  ContentKind.audiobook => l.browserKindAudiobook,
};

/// Opens the menu of an entry where the pointer or its button is.
typedef EntryMenu = void Function({Offset? origin, Rect? anchor});

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.entry,
    required this.item,
    required this.label,
    required this.fileNames,
    required this.onTap,
    required this.wide,
    required this.lengths,
    required this.sizes,
    this.autofocus = false,
    this.focusNode,
    this.personal = false,
    this.kind,
    this.onMenu,
    this.onItemMenu,
  });

  final BrowseEntry entry;

  /// LIB-025: what a folder holds, as the core decided.
  final FolderContent? kind;
  final LibraryItem? item;
  final String label;
  final bool fileNames;
  final VoidCallback onTap;
  final bool autofocus;
  final FocusNode? focusNode;

  /// The columns something stands in.
  final bool lengths, sizes;

  /// The folder shows stills.
  final bool wide;

  /// UI-034: a folder of an open personal library.
  final bool personal;

  /// «Это не то», «Перенести в Личное» and back; null: nothing to do.
  final EntryMenu? onMenu;

  /// A recognized file: the menu of its title or song.
  final ValueChanged<Offset>? onItemMenu;

  IconData get _icon {
    final e = entry;
    if (e.isFolder) {
      return personal ? Icons.folder_special_rounded : Icons.folder_rounded;
    }
    if (e.isDiscImage) return Icons.album_outlined;
    return switch (item?.kind) {
      ItemKind.movie => Icons.movie_outlined,
      ItemKind.episode || ItemKind.show => Icons.tv_outlined,
      ItemKind.track => Icons.music_note_outlined,
      null =>
        e.mediaType == MediaType.audio
            ? Icons.audio_file_outlined
            : Icons.video_file_outlined,
    };
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    final e = entry;
    final i = item;
    final columns = !d.isCompact(context);
    final runtime = e.isFolder ? '' : formatRuntime(l, e.durationMs);
    final size = e.isFolder
        ? (e.fileCount == null ? '' : l.browserFileCount(e.fileCount!))
        : (e.sizeBytes ?? 0) > 0
        ? formatSize(l, locale, e.sizeBytes!)
        : '';
    final meta = <String>[
      // The other name: the file's when titles show, the title's when names
      // show.
      if (i != null && !e.isFolder) fileNames ? i.title : e.name,
      if (personal) l.browserInPersonal,
      // Movies and music are what a folder usually holds: only the other
      // kinds, and the user's own choice, are named.
      if (kind case final k? when !personal)
        if (k.overridden)
          l.browserKindChanged(contentKindLabel(l, k.kind))
        else if (k.kind == ContentKind.ownVideo ||
            k.kind == ContentKind.audiobook)
          contentKindLabel(l, k.kind),
      if (!e.isFolder && i == null) l.browserNotRecognized,
      if (!columns) ...[runtime, size],
    ].where((s) => s.isNotEmpty).join(' · ');
    final menu = onMenu;
    return ThingRow(
      autofocus: autofocus,
      focusNode: focusNode,
      picture: EntryPicture(
        icon: _icon,
        url: _FileBrowserScreenState._pictureOf(context, i),
        seed: i?.id ?? e.relPath,
        wide: wide,
        folder: e.isFolder,
      ),
      title: label,
      detail: meta,
      detailLines: columns ? 1 : 2,
      facts: columns
          ? [
              if (lengths) (text: runtime, width: 92),
              if (sizes) (text: size, width: 84),
            ]
          : const [],
      trailing: e.isFolder ? const RowChevron() : null,
      onTap: onTap,
      onMenu: menu == null ? onItemMenu : (at) => menu(origin: at),
      actions: [
        if (menu != null)
          Builder(
            builder: (context) => RowButton(
              key: ValueKey('browser-menu-${e.relPath}'),
              icon: Icons.more_horiz_rounded,
              label: l.commonMore,
              onPressed: () => menu(anchor: boxOf(context)),
            ),
          ),
      ],
    );
  }
}
