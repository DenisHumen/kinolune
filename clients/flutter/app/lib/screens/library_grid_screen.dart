// SPDX-License-Identifier: MPL-2.0
//
// Library grid of Movies and TV Shows (UI-008): 2:3 posters or a list,
// combinable filter chips from the library facets, a sort menu saved per
// view, an alphabet index, watch badges and a context menu. Items load page
// by page (PagedItems) and the grid builds only what is on screen. On the
// v0 fallback (Rust core off) the filters are hidden.

import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show toBeginningOfSentenceCase;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion, PaWaiting;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/library_queries.dart';
import '../library/live_upload_card.dart';
import '../library/paged_items.dart';
import '../library/show_unwatched.dart';
import '../library/while_seen.dart';
import '../review/review_marks.dart';
import '../services/app_services.dart';
import '../services/preferences.dart';
import '../shell/app_shell.dart';
import '../shell/breakpoints.dart';
import '../shell/inline_title.dart';
import '../sync/live_progress.dart';
import '../theme/kinolune_theme.dart';
import '../tv_mode/library/tv_library.dart';
import '../tv_mode/library/tv_marks.dart';
import '../tv_mode/parts/tv_parts.dart' show tvPx;
import '../tv_mode/parts/tv_shade.dart';
import '../tv_mode/tv_root.dart';
import '../widgets/alphabet_scrubber.dart';
import '../widgets/anchored_grid.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import '../widgets/genre_names.dart';
import '../widgets/hero_scrim.dart';
import '../widgets/glass_pill.dart';
import '../widgets/k_overlays.dart' show showKSheet;
import '../widgets/k_panel.dart';
import '../widgets/library_empty_reason.dart';
import '../widgets/liquid_tabs.dart';
import '../widgets/named_field.dart';
import '../widgets/poster_art.dart';
import '../widgets/reach_art.dart';
import '../widgets/type_to_search.dart';
import '../widgets/waiting.dart';
import '../widgets/watched_art.dart';
import '../widgets/watched_dim.dart' show WatchedDim;
import 'add_source_dialog.dart' show showAddSourceDialog;
import 'library_item_menu.dart';
import 'onboarding_screen.dart' show FindSourcesButton;
import 'playback.dart' show playVideo;
import 'routes.dart';
import 'search_seasons.dart';
import 'title_banner.dart';
import 'title_facts.dart';

export '../widgets/glass_pill.dart' show FilterPill;

/// How long a title counts as "new" after it was added.
const newBadgeAge = Duration(days: 14);

/// Sort fields in the menu, with the direction picked first.
const _sortDefaults = <SortField, bool>{
  SortField.title: false,
  SortField.added: true,
  SortField.year: true,
  SortField.lastWatched: true,
  SortField.duration: false,
  SortField.userRating: true,
};

String _sortLabel(AppLocalizations l, SortField f) => switch (f) {
  SortField.title => l.librarySortTitle,
  SortField.year => l.librarySortYear,
  SortField.added => l.librarySortAdded,
  SortField.duration => l.librarySortDuration,
  SortField.lastWatched => l.librarySortLastWatched,
  SortField.userRating => l.librarySortRating,
};

String _resolutionLabel(VideoResolution r) => switch (r) {
  VideoResolution.sd => 'SD', // l10n-ignore
  VideoResolution.hd => '720p', // l10n-ignore
  VideoResolution.fullHd => '1080p', // l10n-ignore
  VideoResolution.uhd => '4K', // l10n-ignore
};

String _hdrLabel(HdrFilter h) => switch (h) {
  HdrFilter.sdr => 'SDR', // l10n-ignore
  HdrFilter.anyHdr => 'HDR', // l10n-ignore
  HdrFilter.hdr10 => 'HDR10', // l10n-ignore
  HdrFilter.hdr10Plus => 'HDR10+', // l10n-ignore
  HdrFilter.dolbyVision => 'Dolby Vision', // l10n-ignore
  HdrFilter.hlg => 'HLG', // l10n-ignore
};

/// Poster grid (or list) for Movies and Shows.
class LibraryGridScreen extends StatefulWidget {
  const LibraryGridScreen({super.key, required this.kind});

  final ItemKind kind; // movie or show

  @override
  State<LibraryGridScreen> createState() => _LibraryGridScreenState();
}

class _LibraryGridScreenState extends State<LibraryGridScreen> {
  late AppServices _services;
  LibraryQueries get _queries => _services.queries;
  String get _view => widget.kind == ItemKind.show ? 'shows' : 'movies';

  final _scroll = ScrollController();
  ViewPrefs? _prefs;
  LibrarySort _sort = const LibrarySort();
  LibraryFilter _filter = const LibraryFilter();

  /// UI-070: search right on the tab. [_found] is what the library's search
  /// gives for [_searchCtl]'s text, of this tab's kind only; null while the
  /// field is empty (the usual grid). Shows are followed by their seasons
  /// (UI-071).
  final _searchCtl = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'library-tab-search');
  List<Object>? _found;
  int _searchSeq = 0;
  Timer? _searchDebounce;
  bool _list = false;

  /// The field stands open: the sign in the toolbar was pressed, a key was
  /// typed, or there are words in it (DSN-053: folded it costs no line).
  bool _searching = false;

  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  /// Left empty it folds away again.
  void _onSearchFocus() {
    if (_searchFocus.hasFocus || !_searching || _searchCtl.text.isNotEmpty) {
      return;
    }
    setState(() => _searching = false);
  }

  PagedItems? _paged;
  int _pagedGeneration = -1;
  LibraryFacets? _facets;
  List<AlphabetEntry> _alphabet = const [];

  /// Until then the room of the index is kept: the wall does not jump.
  bool _alphabetRead = false;
  Map<String, ItemBadge> _badges = const {};
  StreamSubscription<Map<String, ItemBadge>>? _badgeSub;

  // Layout of the item sliver, for alphabet jumps.
  SliverConstraints? _itemConstraints;

  bool _started = false;

  /// The title under the pointer or the focus, for the banner (BUG-203).
  final _selected = ValueNotifier<LibraryItem?>(null);
  final _choose = Debouncer(const Duration(milliseconds: 200));

  /// What the banner showed last: it stays while a new page loads.
  LibraryItem? _shown;

  /// The banner's title after a library change, until its page loads again.
  LibraryItem? _pendingSelected;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _services = Services.of(context);
    final tv = KDensity.of(context).isTv;
    // The TV mode over a wall that was open: its marks were not read
    // (BUG-765).
    if (_paged case final p? when tv && !_tv) unawaited(_loadMarks(p));
    _tv = tv;
    if (_started) return;
    _started = true;
    HardwareKeyboard.instance.addHandler(_typeToSearch);
    _scroll.addListener(_placeIndex);
    _searchFocus.addListener(_onSearchFocus);
    _badgeSub = whileSeen(context, () => _queries.badges(widget.kind)).listen(
      (b) => setState(() => _badges = b),
      onError: (Object e) => debugPrint('Badges not read: $e'),
    );
    // LIB-028: the empty state gives way to the first card on its way.
    _services.liveUploads.addListener(_onLive);
    // UI-069: «Просмотренное в конце списка» re-sorts the open grid.
    _services.watchedLast.addListener(_onWatchedLast);
    unawaited(_loadPrefs());
  }

  Future<void> _loadPrefs() async {
    final layout = await _services.preferences.read(
      Preferences.libraryLayout(_view),
    );
    ViewPrefs prefs;
    try {
      prefs = await _queries.viewPrefs(_view);
    } catch (_) {
      prefs = ViewPrefs(_view);
    }
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _sort = prefs.sort;
      _list = layout == 'list';
    });
    _requery();
  }

  LibraryQuery get _query => LibraryQuery(
    widget.kind,
    filter: _filter,
    sort: _sort,
    watchedLast: _services.watchedLast.value,
  );

  void _onWatchedLast() {
    if (_prefs != null) _requery();
  }

  void _requery() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _tvChoice.value++;
    });
    _paged?.removeListener(_onPaged);
    _paged?.dispose();
    _pagedGeneration = -1;
    // The banner must not keep a title the new result may not have.
    _choose.cancel();
    _selected.value = null;
    _pendingSelected = null;
    _paged = PagedItems(
      _queries,
      _query,
      follow: (read) => whileSeen(context, read),
    )..addListener(_onPaged);
    _alphabet = const [];
    _alphabetRead = false;
    // BUG-121: the saved view may arrive between the first build and the first
    // layout; a position without dimensions throws on jumpTo.
    if (_scroll.hasClients && _scroll.position.hasContentDimensions) {
      _scroll.jumpTo(0);
    }
    setState(() {});
  }

  /// A new first page (query change or library change): refresh the index
  /// and the facets.
  void _onPaged() {
    final p = _paged;
    if (p == null) return;
    final gen = p.generation;
    if (gen != _pagedGeneration) {
      _pagedGeneration = gen;
      _refreshSelected(p);
      unawaited(_loadIndex(p));
      unawaited(_loadMarks(p));
      if (_queries.supportsFilters) unawaited(_loadFacets());
    }
    setState(() {});
  }

  /// A library change: the banner shows the fresh copy of its title, or
  /// the first item while that title is not in a loaded page (it was
  /// removed, or its page loads again when the grid builds it).
  void _refreshSelected(PagedItems p) {
    final sel = _selected.value ?? _pendingSelected;
    if (sel == null) return;
    final fresh = p.loaded(sel.id);
    _selected.value = fresh;
    _pendingSelected = fresh == null ? sel : null;
  }

  Future<void> _loadIndex(PagedItems p) async {
    if (_sort.field != SortField.title) {
      _alphabetRead = true;
      return;
    }
    try {
      final a = await _queries.alphabetIndex(p.query);
      if (!mounted || !identical(p, _paged)) return;
      setState(() {
        _alphabet = usefulAlphabet(a);
        _alphabetRead = true;
      });
    } catch (_) {
      // No index; the grid still scrolls.
      if (mounted && identical(p, _paged)) {
        setState(() => _alphabetRead = true);
      }
    }
  }

  Future<void> _loadFacets() async {
    try {
      final f = await _queries.facets(widget.kind);
      if (!mounted) return;
      setState(() => _facets = f);
      _tvChoice.value++;
    } catch (_) {
      // Chips need facets; without them only the watch chips show.
    }
  }

  void _setSort(LibrarySort s) {
    if (s == _sort) return;
    _sort = s;
    final prefs = _prefs ?? ViewPrefs(_view);
    _prefs = ViewPrefs(
      _view,
      sort: s,
      foldersFirst: prefs.foldersFirst,
      filter: prefs.filter,
    );
    unawaited(_queries.setViewPrefs(_prefs!).catchError((_) {}));
    _requery();
  }

  void _setFilter(LibraryFilter f) {
    _filter = f;
    _requery();
  }

  void _setList(bool list) {
    setState(() => _list = list);
    unawaited(
      _services.preferences.write(
        Preferences.libraryLayout(_view),
        list ? 'list' : null,
      ),
    );
  }

  _Toolbar get _toolbar => _Toolbar(
    sort: _sort,
    onSort: _setSort,
    list: _list,
    onList: _setList,
    filters: _queries.supportsFilters,
    filter: _filter,
    facets: _facets,
    onFilter: _setFilter,
    onSearch: _searching ? null : _openSearch,
  );

  void _onLive() {
    if (mounted && _paged?.total == 0) setState(() {});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_typeToSearch);
    _searchDebounce?.cancel();
    _searchCtl.dispose();
    _searchFocus.dispose();
    _services.liveUploads.removeListener(_onLive);
    _services.watchedLast.removeListener(_onWatchedLast);
    _badgeSub?.cancel();
    _paged?.removeListener(_onPaged);
    _paged?.dispose();
    _scroll.dispose();
    _choose.dispose();
    _selected.dispose();
    _indexTop.dispose();
    _tvAt.dispose();
    _tvChoice.dispose();
    for (final t in [_tvSaidGone, _tvHeld, _tvFastStep, _tvFastEnd]) {
      t?.cancel();
    }
    _tvFastNode.dispose();
    _tvSaid.dispose();
    super.dispose();
  }

  /// The pointer or the focus came to [item]; passing over a poster on the
  /// way does not count.
  void _highlight(LibraryItem item, bool on, [BuildContext? tile]) {
    if (KDensity.of(context).isTv) {
      _tvFocused(item, on, tile);
      return;
    }
    if (!on) return;
    _choose(() {
      if (!mounted) return;
      _pendingSelected = null;
      _selected.value = item;
    });
  }

  // ------------------------------------------------------- the TV (DSN-066)

  /// The poster with the focus: only it says its name.
  final _tvAt = ValueNotifier<String?>(null);
  FocusNode? _tvLast;
  bool _tvInWall = false, _tvOnButton = false;

  /// Told after every choice, for the open sheet.
  final _tvChoice = ValueNotifier(0);

  void _tvFocused(LibraryItem item, bool on, BuildContext? tile) {
    if (!on) {
      if (_tvAt.value == item.id) _tvAt.value = null;
      setState(() => _tvInWall = false);
      return;
    }
    _tvAt.value = item.id;
    _tvLast = FocusManager.instance.primaryFocus;
    setState(() => _tvInWall = true);
    if (tile != null) _tvPlaceRow(tile);
  }

  /// The first row stands under the name of the page; any other goes to one
  /// place at the top, and two whole rows are seen.
  void _tvPlaceRow(BuildContext tile) {
    // After the frame in which the focus scrolls to its own element.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final first = _itemConstraints?.precedingScrollExtent;
      if (!mounted || !tile.mounted || !_scroll.hasClients || first == null) {
        return;
      }
      final box = tile.findRenderObject();
      final view = Scrollable.maybeOf(tile)?.context.findRenderObject();
      if (box is! RenderBox || !box.attached || view == null) return;
      final p = _scroll.position;
      final at = p.pixels + box.localToGlobal(Offset.zero, ancestor: view).dy;
      final to = (at - first < box.size.height ? 0.0 : at - tvPx(120)).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if ((to - p.pixels).abs() < .5) return;
      if (PaMotion.of(context).reduceMotion) {
        p.jumpTo(to);
      } else {
        unawaited(
          p.animateTo(to, duration: KMotion.page, curve: Curves.easeOutCubic),
        );
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Widget _tvHead(AppLocalizations l, bool movies, int? total) => TvLibraryHead(
    empty: total == 0 && _filter.isEmpty,
    title: movies ? l.navMovies : l.navShows,
    count: total,
    choice: tvChoiceWords(
      l,
      toBeginningOfSentenceCase(_sortLabel(l, _sort.field)),
      [
        if (_filter.favorites) l.homeFavorites,
        if (_queries.supportsFilters)
          for (final (_, chips) in _toolbar.groups(l))
            for (final c in chips)
              if (c is FilterPill && c.selected) c.label,
      ],
    ),
    reachable: _tvInWall || _tvOnButton || total == 0,
    last: () => _tvLast,
    onFocus: (f) {
      // The open sheet has the remote: it comes back to the button.
      if (!f && (TvRoot.maybeOf(context)?.shows(TvSlot.sheet) ?? false)) return;
      setState(() => _tvOnButton = f);
    },
    onOpen: () => showTvChoices(
      context,
      title: l.librarySortHeading,
      changes: _tvChoice,
      groups: () => _tvGroups(l),
    ),
  );

  List<TvMark> _tvMarks = const [];
  bool _tv = false;

  /// Said large over the wall while it jumps.
  final _tvSaid = ValueNotifier<String?>(null);
  Timer? _tvSaidGone;

  /// The posters that are built, by their place.
  final _tvTiles = <int, BuildContext>{};

  Future<void> _loadMarks(PagedItems p) async {
    if (!KDensity.of(context).isTv) return;
    final l = context.l10n;
    var marks = const <TvMark>[];
    try {
      marks = switch (_sort.field) {
        SortField.title => [
          for (final e in await _queries.alphabetIndex(p.query))
            TvMark(e.letter, e.offset),
        ],
        final field => tvMarks(
          l,
          field,
          (await _queries.query(p.query, limit: 1 << 30)).items,
          _services.clock(),
          values:
              field == SortField.lastWatched || field == SortField.userRating
              ? await _queries.sortValues(widget.kind, field)
              : const {},
        ),
      };
    } catch (_) {
      // No marks; the arrows still walk the wall.
    }
    if (!mounted || !identical(p, _paged)) return;
    _tvMarks = marks;
    _tvChoice.value++;
  }

  Widget _tvBuilt(int index, BuildContext tile, Widget child) {
    _tvTiles
      ..removeWhere((_, c) => !c.mounted)
      ..[index] = tile;
    return child;
  }

  int? get _tvIndex {
    final id = _tvAt.value;
    if (id == null) return null;
    for (final i in _tvTiles.keys) {
      if (_paged?.itemAt(i)?.id == id) return i;
    }
    return null;
  }

  /// The rewind keys of a remote and the triggers of a gamepad: to the next
  /// mark or the one before.
  KeyEventResult _tvKey(FocusNode _, KeyEvent event) {
    final fast = _tvFastKey(event);
    if (fast != KeyEventResult.ignored) return fast;
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.mediaFastForward || LogicalKeyboardKey.pageDown => 1,
      LogicalKeyboardKey.mediaRewind || LogicalKeyboardKey.pageUp => -1,
      _ => 0,
    };
    final at = _tvIndex;
    if (step == 0 || at == null || _tvMarks.length < 2) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      final mark = tvMarkFrom(_tvMarks, at, step);
      if (mark != null) _tvGo(mark);
    }
    return KeyEventResult.handled;
  }

  // -------------------------------------------------- an arrow that is held

  /// A held «Up» or «Down» goes by whole screens after this.
  static const _tvFastAfter = Duration(milliseconds: 1500);

  /// How long a screen stays: long enough to read its mark.
  static const _tvFastEvery = Duration(milliseconds: 220);

  /// No repeat for this long: the key was let go, though nobody said so.
  static const _tvFastLost = Duration(milliseconds: 700);

  /// Fewer titles are walked row by row.
  static const _tvFastFrom = 60;

  /// Has the keys while the posters fly by: the one that had them is gone.
  final _tvFastNode = FocusNode(
    debugLabel: 'tv-library-fast',
    skipTraversal: true,
    canRequestFocus: false,
  );
  Timer? _tvHeld, _tvFastStep, _tvFastEnd;
  int _tvFastBy = 0, _tvFastRow = 0, _tvFastColumn = 0, _tvColumns = 1;

  KeyEventResult _tvFastKey(KeyEvent event) {
    final by = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowUp => -1,
      _ => 0,
    };
    if (by == 0) return KeyEventResult.ignored;
    switch (event) {
      case KeyDownEvent():
        _tvHeld?.cancel();
        _tvHeld = Timer(_tvFastAfter, () => _tvFastBegin(by));
      case KeyRepeatEvent() when _tvFastBy != 0:
        _tvFastEnd?.cancel();
        _tvFastEnd = Timer(_tvFastLost, _tvFastLand);
      case KeyUpEvent():
        _tvHeld?.cancel();
        _tvFastLand();
      default:
    }
    return _tvFastBy == 0 ? KeyEventResult.ignored : KeyEventResult.handled;
  }

  void _tvFastBegin(int by) {
    final at = _tvIndex, c = _itemConstraints;
    if (!mounted ||
        at == null ||
        c == null ||
        (_paged?.total ?? 0) < _tvFastFrom) {
      return;
    }
    final layout = _gridDelegate(KDensity.of(context)).getLayout(c);
    _tvColumns = 1;
    while (_tvColumns < 20 &&
        layout.getGeometryForChildIndex(_tvColumns).scrollOffset <= 0) {
      _tvColumns++;
    }
    _tvFastBy = by;
    _tvFastRow = at ~/ _tvColumns;
    _tvFastColumn = at % _tvColumns;
    _tvFastNode
      ..canRequestFocus = true
      ..requestFocus();
    _tvFastEnd = Timer(_tvFastLost, _tvFastLand);
    _tvFastMove();
    _tvFastStep = Timer.periodic(_tvFastEvery, (_) => _tvFastMove());
  }

  /// Two rows are on the screen: the next two.
  void _tvFastMove() {
    final total = _paged?.total ?? 0;
    if (!mounted || total == 0) return;
    final last = (total - 1) ~/ _tvColumns;
    _tvFastRow = (_tvFastRow + 2 * _tvFastBy).clamp(0, last);
    final first = _tvFastRow * _tvColumns;
    _tvSaid.value = tvMarkAt(_tvMarks, first)?.label;
    if (first == 0) {
      _scroll.jumpTo(0);
    } else {
      _jumpTo(first, above: tvPx(120));
    }
  }

  void _tvFastLand() {
    if (_tvFastBy == 0) return;
    _tvFastBy = 0;
    _tvFastStep?.cancel();
    _tvFastEnd?.cancel();
    _tvSaid.value = null;
    if (!mounted) return;
    final total = _paged?.total ?? 0;
    _tvFocusAt(
      (_tvFastRow * _tvColumns + _tvFastColumn).clamp(0, total - 1),
      60,
      after: () => _tvFastNode.canRequestFocus = false,
    );
  }

  void _tvGo(TvMark mark) {
    _tvSaid.value = mark.label;
    _tvSaidGone?.cancel();
    _tvSaidGone = Timer(const Duration(milliseconds: 900), () {
      _tvSaid.value = null;
    });
    _jumpTo(mark.offset);
    _tvFocusAt(mark.offset, 60);
  }

  /// The poster may have to be loaded first: it is waited for, [frames] at
  /// most.
  void _tvFocusAt(int index, int frames, {VoidCallback? after}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tile = _tvTiles[index];
      if (tile != null && tile.mounted && _paged?.itemAt(index) != null) {
        for (final n in FocusScope.of(tile).traversalDescendants) {
          var inside = false;
          n.context?.visitAncestorElements((e) {
            inside = identical(e, tile);
            return !inside;
          });
          if (!inside) continue;
          n.requestFocus();
          after?.call();
          return;
        }
      }
      if (frames > 0) _tvFocusAt(index, frames - 1, after: after);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  List<(String, List<TvChoice>)> _tvGoTo(AppLocalizations l) => [
    (
      l.libraryJumpTo,
      [
        for (final m in _tvMarks)
          TvChoice(
            id: 'mark-${m.offset}',
            label: m.label,
            chosen: false,
            onTap: () {
              TvRoot.maybeOf(context)?.hide(TvSlot.sheet);
              _tvGo(m);
            },
          ),
      ],
    ),
  ];

  List<(String, List<TvChoice>)> _tvGroups(AppLocalizations l) {
    final t = _toolbar;
    final cleared = !_filter.isEmpty;
    return [
      if (cleared || _tvMarks.length > 1)
        (
          '',
          [
            // BUG-686: all of them at once, and back to the wall.
            if (cleared)
              TvChoice(
                id: 'filter-clear',
                label: l.libraryFilterClear,
                chosen: false,
                onTap: () {
                  TvRoot.maybeOf(context)?.hide(TvSlot.sheet);
                  _setFilter(const LibraryFilter());
                },
              ),
            if (_tvMarks.length > 1)
              TvChoice(
                id: 'go-to',
                label: l.libraryJumpTo,
                chosen: false,
                onTap: () => showTvChoices(
                  context,
                  title: l.libraryJumpTo,
                  changes: _tvChoice,
                  groups: () => _tvGoTo(l),
                ),
              ),
          ],
        ),
      (
        l.librarySortHeading,
        [
          for (final f in _sortDefaults.keys)
            TvChoice(
              id: 'sort-${f.name}',
              label: toBeginningOfSentenceCase(_sortLabel(l, f)),
              chosen: f == _sort.field,
              // Picking the current one turns the order around.
              icon: _sort.descending
                  ? Icons.arrow_downward_rounded
                  : Icons.arrow_upward_rounded,
              onTap: () => t.onSort(
                f == _sort.field
                    ? LibrarySort(field: f, descending: !_sort.descending)
                    : LibrarySort(field: f, descending: _sortDefaults[f]!),
              ),
            ),
        ],
      ),
      if (t.filters)
        for (final (n, (name, chips)) in t.groups(l).indexed)
          (
            name,
            [
              // With the watch marks: what the person did with a title.
              if (n == 0)
                TvChoice(
                  id: 'filter-favorites',
                  label: l.homeFavorites,
                  chosen: _filter.favorites,
                  onTap: () =>
                      _setFilter(t._copy(favorites: !_filter.favorites)),
                ),
              for (final c in chips)
                if (c is FilterPill)
                  TvChoice(
                    id: (c.key! as ValueKey<String>).value,
                    label: c.label,
                    chosen: c.selected,
                    onTap: c.onTap,
                  ),
            ],
          ),
    ];
  }

  /// Height of the banner; 0 where there is none: on touch screens and in a
  /// window too low for it and a row of posters.
  double _bannerHeight(KDensity d) {
    // DSN-066: on a TV the wall is all there is, a picture would argue with
    // it.
    if (d.isPhone || d.isTv) return 0;
    final screen = MediaQuery.sizeOf(context).height;
    return screen < 600 ? 0 : (screen * .38).clamp(300.0, 460.0);
  }

  /// The banner with the chosen title, the first one until then.
  Widget _banner(KDensity d, double height, PagedItems? paged, int? total) =>
      ValueListenableBuilder<LibraryItem?>(
        valueListenable: _selected,
        builder: (context, chosen, _) {
          final item =
              chosen ??
              (total == 0 ? null : paged?.itemAt(0)) ??
              (total == null ? _shown : null);
          _shown = item;
          if (height == 0 || item == null) {
            // The place is kept while the wall is read: it does not jump.
            return height == 0 || total != null
                ? const SizedBox.shrink()
                : PaWaiting(child: WaitingWords(height: height, bottom: 24));
          }
          return _LibraryBanner(
            item: item,
            height: height,
            chosen: chosen != null,
          );
        },
      );

  /// The alphabet index stands under the banner and rises with it as the
  /// page scrolls.
  final _indexTop = ValueNotifier<double>(0);
  double _indexMinTop = 0;
  double _indexOffset = 0;

  void _placeIndex() {
    final scrolled = _scroll.hasClients && _scroll.position.hasPixels
        ? _scroll.position.pixels
        : 0.0;
    final top = _indexOffset - scrolled;
    _indexTop.value = top > _indexMinTop ? top : _indexMinTop;
  }

  CardGridDelegate _gridDelegate(KDensity d) => CardGridDelegate(
    foldGutter: d.foldGutter,
    // UI-072: three posters across a phone, not two; two with large text, or
    // nothing is left of the names (BUG-218).
    minItemWidth: d.isTv || !d.isCompact(context)
        ? d.posterWidth
        : MediaQuery.textScalerOf(context).scale(10) > 15
        ? 140
        : 92,
    mainSpacing: d.isTv ? tvPx(28) : (d.isCompact(context) ? 14 : 18),
    crossSpacing: d.gap,
    artAspect: 1.5,
    extraHeight: cardCaptionHeight(
      d,
      MediaQuery.textScalerOf(context),
      _titleLines(d),
    ),
  );

  /// BUG-203: a name is cut only when two lines do not hold it; a phone
  /// keeps its dense wall.
  int _titleLines(KDensity d) => d.isPhone || d.isTv ? 1 : 2;

  /// BUG-731: as tall as its two lines and the bar need with large text.
  double _rowExtent(KDensity d) {
    final scaler = MediaQuery.textScalerOf(context);
    return math
        .max(
          d.isTv ? 104 : 88,
          20 +
              scaler.scale(d.type.caption) * 1.3 +
              scaler.scale(d.type.caption2) * 1.5 +
              9,
        )
        .ceilToDouble();
  }

  /// Scrolls so that item [index] is at the top, with room [above] it.
  void _jumpTo(int index, {double above = 0}) {
    final c = _itemConstraints;
    if (c == null || !_scroll.hasClients) return;
    final d = KDensity.of(context);
    final offset = _list && !d.isTv
        ? index * _rowExtent(d)
        : _gridDelegate(d)
              .getLayout(c)
              .getGeometryForChildIndex(index)
              .scrollOffset;
    final pos = _scroll.position;
    _scroll.jumpTo(
      (c.precedingScrollExtent + offset - above).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      ),
    );
  }

  bool _isNew(LibraryItem item, ItemBadge? badge) {
    final added = item.addedAt;
    if (added == null || badge != null) return false;
    return _services.clock().difference(added) <= newBadgeAge;
  }

  void _openMenu(LibraryItem item, Offset position) => showLibraryItemMenu(
    context,
    item,
    position: position,
    badge: _badges[item.id],
  );

  void _onSearch(String text) {
    _searchDebounce?.cancel();
    final q = text.trim();
    if (q.isEmpty) {
      _searchSeq++;
      if (_found != null) setState(() => _found = null);
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 200), () async {
      final seq = ++_searchSeq;
      List<Object> hits;
      try {
        final found = [
          for (final i in await _services.library.search(q, limit: 200))
            if (i.kind == widget.kind) i,
        ];
        hits = widget.kind == ItemKind.show
            ? await withSeasons(_services.library, found)
            : found;
      } catch (_) {
        hits = const [];
      }
      if (!mounted || seq != _searchSeq) return;
      setState(() => _found = hits);
    });
  }

  void _clearSearch() {
    _searchCtl.clear();
    _onSearch('');
    // Cleared with the mouse from outside the field: nothing left to show.
    if (!_searchFocus.hasFocus) setState(() => _searching = false);
  }

  /// UI-070: on a computer, typing on the tab starts its search: the first
  /// printable key goes into the field. Esc in the field clears it.
  bool _typeToSearch(KeyEvent e) {
    if (!mounted || _searchFocus.hasFocus) return false;
    final ch = typedForSearch(context, e);
    if (ch == null) return false;
    _searchCtl.text = _searchCtl.text + ch;
    _searchCtl.selection = TextSelection.collapsed(
      offset: _searchCtl.text.length,
    );
    _openSearch();
    _onSearch(_searchCtl.text);
    return true;
  }

  Widget _searchField(
    KDensity d,
    AppLocalizations l,
    bool movies,
    double right,
  ) => Padding(
    padding: EdgeInsets.fromLTRB(d.pageInsets.left, 0, right, d.isTv ? 14 : 12),
    // Back (Escape, a gamepad's B) clears the words; on an empty field it
    // goes on to the page's own Back, so the TV remote is never trapped
    // here (tv_focus_test).
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        final back =
            e.logicalKey == LogicalKeyboardKey.escape ||
            e.logicalKey == LogicalKeyboardKey.gameButtonB;
        if (!back || _searchCtl.text.isEmpty) return KeyEventResult.ignored;
        if (e is KeyDownEvent) _clearSearch();
        return KeyEventResult.handled;
      },
      child: NamedField(
        name: movies ? l.librarySearchMovies : l.librarySearchShows,
        controller: _searchCtl,
        child: TextField(
          autocorrect: false,
          key: const ValueKey('library-tab-search'),
          controller: _searchCtl,
          focusNode: _searchFocus,
          // BUG-332: on a computer a field selects its text when it gets the
          // focus; the letter that started the search ([_typeToSearch])
          // would be replaced by the next one.
          selectAllOnFocus: false,
          onChanged: _onSearch,
          textInputAction: TextInputAction.search,
          decoration: searchDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search),
            hintText: movies ? l.librarySearchMovies : l.librarySearchShows,
            suffixIcon: _searchCtl.text.isEmpty
                ? null
                : IconButton(
                    key: const ValueKey('library-tab-search-clear'),
                    icon: const Icon(Icons.close),
                    tooltip: l.librarySearchClear,
                    onPressed: _clearSearch,
                  ),
          ),
        ),
      ),
    ),
  );

  /// The same widget while nothing changed: the bar is told only of news.
  Widget get _barOptions {
    final active = !_filter.isEmpty;
    final last = _barOptionsButton;
    return last != null && last.active == active
        ? last
        : _barOptionsButton = _BarOptionsButton(
            active: active,
            onTap: _openOptions,
          );
  }

  _BarOptionsButton? _barOptionsButton;

  /// DSN-046: view, sorting and filters of the phone in one sheet; every
  /// pick applies at once, the page behind shows it.
  Future<void> _openOptions() => showKSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    useRootNavigator: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (context) => StatefulBuilder(
      builder: (context, update) => _OptionsSheet(
        toolbar: _Toolbar(
          sort: _sort,
          onSort: (s) {
            _setSort(s);
            update(() {});
          },
          list: _list,
          onList: (v) {
            _setList(v);
            update(() {});
          },
          filters: _queries.supportsFilters,
          filter: _filter,
          facets: _facets,
          onFilter: (f) {
            _setFilter(f);
            update(() {});
          },
        ),
      ),
    ),
  );

  Widget _foundSliver(KDensity d, List<Object> found) => AnchoredSliverGrid(
    gridDelegate: _gridDelegate(d),
    delegate: SliverChildBuilderDelegate((context, i) {
      final hit = found[i];
      if (hit is SeasonHit) {
        return LayoutBuilder(
          builder: (context, c) => SeasonCard(
            key: ValueKey('library-season-${hit.show.id}-${hit.season}'),
            hit: hit,
            width: c.maxWidth,
          ),
        );
      }
      final item = hit as LibraryItem;
      // [_showRow] scrolls to it.
      return PlacedByPage(
        child: LayoutBuilder(
          builder: (tile, c) => PosterCard(
            key: ValueKey(item.id),
            item: item,
            width: c.maxWidth,
            onTap: () => openItem(context, item),
            onContextMenu: (p) => _openMenu(item, p),
            watched: _badges[item.id]?.state == WatchState.watched,
            reviewMark: false,
            preview: false,
            titleLines: _titleLines(d),
            onHighlight: (h) => _highlight(item, h, tile),
          ),
        ),
      );
    }, childCount: found.length),
  );

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final movies = widget.kind == ItemKind.movie;
    return _build(context, d, l, movies);
  }

  Widget _build(
    BuildContext context,
    KDensity d,
    AppLocalizations l,
    bool movies,
  ) {
    // The phone tab bar has one Library tab for Movies and TV Shows (UI-002);
    // the switch between them lives in the page header.
    final libraryTab = NavLayout.of(context) == NavLayout.tabs;
    final paged = _paged;
    final total = paged?.total;
    final showIndex =
        _sort.field == SortField.title && _alphabet.length > 1 && !d.isTv;
    // BUG-203: the chosen title is a banner on top of the page. On a TV it
    // stays there and the page scrolls under it; on a computer it scrolls
    // away with the page.
    final bannerHeight = _bannerHeight(d);
    final banner = _banner(d, bannerHeight, paged, total);
    final hasBanner = bannerHeight > 0 && (total == null || total > 0);
    // The index is 24 px wide at 4 px from the edge: keep the grid clear of
    // it (it overlapped the last poster column on desktop).
    final indexRoom =
        showIndex ||
        (!_alphabetRead &&
            _sort.field == SortField.title &&
            !d.isTv &&
            (total == null || total >= kAlphabetFrom));
    final right = indexRoom ? d.pageInsets.right + 28 : d.pageInsets.right;
    // UI-080: half open, the middle of the grid is the fold.
    final left = d.foldGutter == null ? d.pageInsets.left : right;
    _indexMinTop = d.safeTop(context) + 56;
    _indexOffset = hasBanner ? bannerHeight + 8 : 0;
    if (showIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _placeIndex();
      });
    }

    final scroll = CustomScrollView(
      controller: _scroll,
      clipBehavior: Clip.none,
      slivers: [
        // Always there, so the field and the chips below keep their state.
        SliverToBoxAdapter(child: banner),
        // UI-072: on the phone the Movies / TV Shows switch is the header:
        // the tab below already says «Библиотека».
        if (libraryTab)
          SliverToBoxAdapter(
            child: InlineTitleAnchor(
              title: movies ? l.navMovies : l.navShows,
              action: _barOptions,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  d.pageInsets.left,
                  d.safeTop(context),
                  d.pageInsets.right,
                  10,
                ),
                child: OverflowBar(
                  key: const ValueKey('library-phone-header'),
                  alignment: MainAxisAlignment.spaceBetween,
                  overflowSpacing: 8,
                  children: [
                    _LibraryKindSwitch(movies: movies),
                    if (d.isCompact(context))
                      _OptionsButton(
                        active: !_filter.isEmpty,
                        onTap: _openOptions,
                      )
                    else if (total != null)
                      Text(
                        movies
                            ? l.libraryMovieCount(total)
                            : l.libraryShowCount(total),
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                  ],
                ),
              ),
            ),
          )
        else if (d.isTv)
          SliverToBoxAdapter(child: _tvHead(l, movies, total))
        else
          SliverToBoxAdapter(
            child: PageTitle(
              movies ? l.navMovies : l.navShows,
              top: hasBanner ? 12 : null,
              trailing: d.isPhone
                  ? _OptionsButton(
                      active: !_filter.isEmpty,
                      onTap: _openOptions,
                    )
                  : total == null
                  ? null
                  : Text(
                      movies
                          ? l.libraryMovieCount(total)
                          : l.libraryShowCount(total),
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
            ),
          ),
        // DSN-046: on a touch screen sorting, the view and the filters are one
        // button of the header; only the picked filters stay in sight.
        if (d.isPhone) ...[
          if (!_filter.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  d.pageInsets.left,
                  0,
                  d.pageInsets.right,
                  12,
                ),
                child: _ActiveFilters(
                  filter: _filter,
                  count: total,
                  movies: movies,
                  onClear: () => _setFilter(const LibraryFilter()),
                ),
              ),
            ),
        ] else if (!d.isTv)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(d.pageInsets.left, 0, right, 20),
              child: _toolbar,
            ),
          ),
        // Folded into a sign of the toolbar until it is asked for. The phone
        // searches on the Search tab; the field is there once a keyboard has
        // typed into the page (UI-070).
        if (_searching || _searchCtl.text.isNotEmpty)
          SliverToBoxAdapter(
            child: _searchField(
              d,
              l,
              movies,
              d.isPhone ? right : d.pageInsets.right,
            ),
          ),
        if (_found case final found?)
          found.isEmpty
              ? EmptySliver(
                  child: EmptyState(
                    icon: Icons.search_off,
                    art: EmptyArt.search,
                    title: l.libraryNoMatches,
                  ),
                )
              : SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    left,
                    d.isTv ? 6 : 0,
                    right,
                    d.bottomOf(context) + 24,
                  ),
                  sliver: _foundSliver(d, found),
                )
        else ...[
          // UI-085: why some of the cards have no colour.
          SliverToBoxAdapter(
            child: ServerOffNotice(
              margin: EdgeInsets.fromLTRB(left, 0, right, 16),
            ),
          ),
          // LIB-028: files on their way into the library, on every device.
          LiveUploadsSliver(
            shows: widget.kind == ItemKind.show,
            gridDelegate: _gridDelegate(d),
            padding: EdgeInsets.fromLTRB(
              left,
              d.isTv ? 6 : 0,
              right,
              d.isTv ? 22 : 18,
            ),
          ),
          if (paged == null || total == null)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(left, d.isTv ? 6 : 0, right, 0),
              sliver: _list && !d.isTv
                  ? WaitingSliver(
                      key: const ValueKey('library-waiting'),
                      label: l.libraryWaiting,
                      child: ListView.builder(
                        primary: false,
                        padding: EdgeInsets.zero,
                        physics: const NeverScrollableScrollPhysics(),
                        itemExtent: _rowExtent(d),
                        itemBuilder: (_, _) => const _WaitingListRow(),
                      ),
                    )
                  : WaitingWall(
                      key: const ValueKey('library-waiting'),
                      grid: _gridDelegate(d),
                      aspect: 2 / 3,
                      // On a TV only the poster in the focus has its name.
                      captioned: !d.isTv,
                    ),
            )
          // BUG-731: a library that was not read is not an empty one.
          else if (total == 0 && paged.error != null)
            EmptySliver(
              child: EmptyState(
                key: const ValueKey('library-error'),
                icon: Icons.error_outline,
                title: l.searchGenreFailed,
                action: KButton(
                  key: const ValueKey('library-retry'),
                  icon: Icons.refresh_rounded,
                  label: l.commonScreenErrorRetry,
                  onPressed: _requery,
                ),
              ),
            )
          // LIB-028: a first file on its way is not an empty library.
          else if (total == 0 &&
              _services.liveUploads
                  .forPage(shows: widget.kind == ItemKind.show)
                  .isNotEmpty)
            const SliverToBoxAdapter(child: SizedBox.shrink())
          else if (total == 0)
            EmptySliver(
              // The scan goes on while the page is open.
              child: CloudSaid(
                builder: (context) => ListenableBuilder(
                  listenable: _services,
                  builder: (context, _) {
                    final why =
                        _filter.isEmpty && !_services.profileControl.restricted
                        ? whyLibraryEmpty(_services, l)
                        : null;
                    // Without trouble it may have only the other kind.
                    final told = why != null && (why.trouble || why.searching)
                        ? why
                        : null;
                    return EmptyState(
                      icon: movies ? Icons.movie_outlined : Icons.tv_outlined,
                      art: _filter.isEmpty ? EmptyArt.library : EmptyArt.search,
                      title:
                          told?.title ??
                          (_filter.isEmpty
                              ? (movies ? l.libraryNoMovies : l.libraryNoShows)
                              : l.libraryNoMatches),
                      message:
                          told?.message ??
                          (!_filter.isEmpty
                              ? null
                              : (_services.profileControl.restricted
                                    ? l.profilesKidEmptyHint
                                    : why != null
                                    ? l.homeEmptyNothingHint
                                    : l.libraryEmptyHint)),
                      // UI-042: back to what was found on the network.
                      action:
                          !(told?.searching ?? false) &&
                              _filter.isEmpty &&
                              !_services.profileControl.restricted
                          ? Wrap(
                              alignment: WrapAlignment.center,
                              spacing: 20,
                              runSpacing: 10,
                              children: [
                                // The one thing to do from a sofa is said whole.
                                if (d.isTv)
                                  KButton(
                                    key: const ValueKey('library-add-source'),
                                    label: l.homeAddSource,
                                    icon: Icons.add_rounded,
                                    onPressed: () =>
                                        showAddSourceDialog(context),
                                  ),
                                const FindSourcesButton(
                                  key: ValueKey('library-find-sources'),
                                ),
                              ],
                            )
                          : null,
                    );
                  },
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                left,
                d.isTv ? 6 : 0,
                right,
                // On a TV the last row has to rise to its place under the
                // banner, or the row above shows its last line there.
                d.bottomOf(context) + (d.isTv ? 48 : 24),
              ),
              sliver: SliverLayoutBuilder(
                builder: (context, c) {
                  _itemConstraints = c;
                  return _list && !d.isTv
                      ? _listSliver(d, paged, total)
                      : _gridSliver(d, paged, total);
                },
              ),
            ),
        ],
      ],
    );

    if (d.isTv) {
      return Focus(
        focusNode: _tvFastNode,
        onKeyEvent: _tvKey,
        child: Stack(
          children: [
            Positioned.fill(child: scroll),
            Positioned.fill(child: TvMarkSaid(label: _tvSaid)),
          ],
        ),
      );
    }
    if (!showIndex) return scroll;
    return Stack(
      children: [
        Positioned.fill(child: scroll),
        ValueListenableBuilder<double>(
          valueListenable: _indexTop,
          builder: (context, top, child) => Positioned(
            right: 4,
            top: top,
            bottom: d.bottomOf(context) + 16,
            child: child!,
          ),
          child: ExcludeFocus(
            child: AlphabetScrubber(
              key: const ValueKey('alphabet-index'),
              entries: _alphabet,
              semanticLabel: l.libraryAlphabetIndex,
              onSelected: (e) => _jumpTo(e.offset),
            ),
          ),
        ),
      ],
    );
  }

  Widget _gridSliver(KDensity d, PagedItems paged, int total) =>
      AnchoredSliverGrid(
        gridDelegate: _gridDelegate(d),
        delegate: SliverChildBuilderDelegate((context, i) {
          final item = paged.itemAt(i);
          if (item == null) return const _WaitingPoster();
          if (item.id == _pendingSelected?.id) {
            // Its page is back after a library change: the banner follows the
            // poster that still holds the focus.
            _pendingSelected = null;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _selected.value == null) _selected.value = item;
            });
          }
          final badge = _badges[item.id];
          Widget card(BuildContext tile, BoxConstraints c, bool captioned) =>
              PosterCard(
                key: ValueKey(item.id),
                item: item,
                width: c.maxWidth,
                onTap: () => openItem(context, item),
                onHighlight: (h) => _highlight(item, h, tile),
                onContextMenu: (p) => _openMenu(item, p),
                // UI-068: muted when watched; the grid knows it already.
                watched: badge?.state == WatchState.watched,
                reviewMark: false,
                // The banner says what the title is.
                preview: false,
                titleLines: _titleLines(d),
                captioned: captioned,
                overlay: _PosterBadges(
                  item: item,
                  library: _services.library,
                  badge: badge,
                  isNew: _isNew(item, badge),
                ),
              );
          // [_tvFocused] scrolls to it.
          return PlacedByPage(
            child: LayoutBuilder(
              builder: (tile, c) => d.isTv
                  ? _tvBuilt(
                      i,
                      tile,
                      ValueListenableBuilder<String?>(
                        valueListenable: _tvAt,
                        builder: (_, at, _) => card(tile, c, at == item.id),
                      ),
                    )
                  : card(tile, c, true),
            ),
          );
        }, childCount: total),
      );

  Widget _listSliver(KDensity d, PagedItems paged, int total) =>
      SliverFixedExtentList(
        itemExtent: _rowExtent(d),
        delegate: SliverChildBuilderDelegate((context, i) {
          final item = paged.itemAt(i);
          if (item == null) return const _WaitingListRow();
          final badge = _badges[item.id];
          return _ListRow(
            key: ValueKey(item.id),
            item: item,
            badge: badge,
            isNew: _isNew(item, badge),
            onHighlight: (h) => _highlight(item, h),
            onTap: () => openItem(context, item),
            onContextMenu: (p) => _openMenu(item, p),
          );
        }, childCount: total),
      );
}

/// Sort, grid/list switch and filter chips.
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.sort,
    required this.onSort,
    required this.list,
    required this.onList,
    required this.filters,
    required this.filter,
    required this.facets,
    required this.onFilter,
    this.onSearch,
  });

  /// Opens the search field; null where it stands open or there is none.
  final VoidCallback? onSearch;

  final LibrarySort sort;
  final ValueChanged<LibrarySort> onSort;
  final bool list;
  final ValueChanged<bool> onList;
  final bool filters;
  final LibraryFilter filter;
  final LibraryFacets? facets;
  final ValueChanged<LibraryFilter> onFilter;

  static Set<T> _toggle<T>(Set<T> s, T v) =>
      s.contains(v) ? ({...s}..remove(v)) : {...s, v};

  LibraryFilter _copy({
    List<String>? genres,
    (int?, int?)? years,
    Set<WatchState>? watched,
    Set<VideoResolution>? resolutions,
    Set<HdrFilter>? hdr,
    bool? favorites,
  }) => LibraryFilter(
    genres: genres ?? filter.genres,
    yearMin: years == null ? filter.yearMin : years.$1,
    yearMax: years == null ? filter.yearMax : years.$2,
    watched: watched ?? filter.watched,
    resolutions: resolutions ?? filter.resolutions,
    hdr: hdr ?? filter.hdr,
    audioFormats: filter.audioFormats,
    audioLanguages: filter.audioLanguages,
    sources: filter.sources,
    favorites: favorites ?? filter.favorites,
  );

  /// The genres as the app says them, each with the names the library keeps
  /// for it: «Comedy» and «комедия» are one chip (BUG-404). In order as they
  /// are said.
  List<MapEntry<String, List<String>>> _genres(AppLocalizations l) {
    final out = <String, List<String>>{};
    for (final g in facets?.genres ?? const <FacetCount<String>>[]) {
      (out[genreName(l, g.value)] ??= []).add(g.value);
    }
    return out.entries.toList()
      ..sort((a, b) => genreOrder(a.key).compareTo(genreOrder(b.key)));
  }

  /// The filters by kind, each with its heading in the phone's sheet.
  List<(String, List<Widget>)> groups(AppLocalizations l) {
    final f = facets;
    final decades = f?.decades ?? const <int>[];
    return [
      (
        l.libraryFilterState,
        [
          for (final (s, label) in [
            (WatchState.unwatched, l.libraryFilterUnwatched),
            (WatchState.inProgress, l.libraryFilterInProgress),
            (WatchState.watched, l.libraryFilterWatched),
          ])
            FilterPill(
              key: ValueKey('filter-watch-${s.name}'),
              label: label,
              selected: filter.watched.contains(s),
              onTap: () => onFilter(_copy(watched: _toggle(filter.watched, s))),
            ),
        ],
      ),
      (
        l.libraryFilterGenres,
        [
          for (final MapEntry(key: name, value: kept) in _genres(l))
            FilterPill(
              key: ValueKey('filter-genre-${kept.first}'),
              label: name,
              selected: filter.genres.any(kept.contains),
              onTap: () => onFilter(
                _copy(
                  genres: filter.genres.any(kept.contains)
                      ? [
                          for (final x in filter.genres)
                            if (!kept.contains(x)) x,
                        ]
                      : [...filter.genres, ...kept],
                ),
              ),
            ),
        ],
      ),
      (
        l.libraryFilterYears,
        [
          for (final y in decades)
            FilterPill(
              key: ValueKey('filter-decade-$y'),
              label: l.libraryDecade(y),
              selected: filter.yearMin == y && filter.yearMax == y + 9,
              onTap: () => onFilter(
                _copy(
                  years: filter.yearMin == y && filter.yearMax == y + 9
                      ? (null, null)
                      : (y, y + 9),
                ),
              ),
            ),
        ],
      ),
      (
        l.libraryFilterQuality,
        [
          for (final r
              in f?.resolutions ?? const <FacetCount<VideoResolution>>[])
            FilterPill(
              key: ValueKey('filter-res-${r.value.name}'),
              label: _resolutionLabel(r.value),
              selected: filter.resolutions.contains(r.value),
              onTap: () => onFilter(
                _copy(resolutions: _toggle(filter.resolutions, r.value)),
              ),
            ),
          for (final h in f?.hdr ?? const <FacetCount<HdrFilter>>[])
            FilterPill(
              key: ValueKey('filter-hdr-${h.value.name}'),
              label: _hdrLabel(h.value),
              selected: filter.hdr.contains(h.value),
              onTap: () => onFilter(_copy(hdr: _toggle(filter.hdr, h.value))),
            ),
        ],
      ),
    ].where((g) => g.$2.isNotEmpty).toList();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final [state, ...rest] = groups(l);
    // The row keeps its order: watched, years, quality, genres.
    final genres = rest
        .where((g) => g.$1 == l.libraryFilterGenres)
        .expand((g) => g.$2);
    final chips = <Widget>[
      if (!filter.isEmpty)
        FilterPill(
          key: const ValueKey('filter-clear'),
          icon: Icons.close,
          label: l.libraryFilterClear,
          selected: false,
          onTap: () => onFilter(const LibraryFilter()),
        ),
      ...state.$2,
      for (final g in rest)
        if (g.$1 != l.libraryFilterGenres) ...g.$2,
      ...genres,
    ];
    // The row is wider than the page on desktop: fade its right edge so it
    // reads as scrollable instead of cut off.
    return FocusTraversalGroup(
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const LinearGradient(
          colors: [KColors.onArt, KColors.onArt, Colors.transparent],
          stops: [0, 0.94, 1],
        ).createShader(r),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.hardEdge,
          child: Row(
            children: [
              _IconPill(
                key: const ValueKey('layout-grid'),
                icon: Icons.grid_view_rounded,
                label: l.libraryViewGrid,
                selected: !list,
                onTap: () => onList(false),
              ),
              const SizedBox(width: 4),
              _IconPill(
                key: const ValueKey('layout-list'),
                icon: Icons.view_list_rounded,
                label: l.libraryViewList,
                selected: list,
                onTap: () => onList(true),
              ),
              if (onSearch case final search?) ...[
                const SizedBox(width: 4),
                _IconPill(
                  key: const ValueKey('library-open-search'),
                  icon: Icons.search,
                  label: l.navSearch,
                  onTap: search,
                ),
              ],
              const SizedBox(width: 12),
              _SortButton(value: sort, onChanged: onSort),
              if (filters && chips.isNotEmpty) ...[
                const SizedBox(width: 16),
                for (final c in chips) ...[c, const SizedBox(width: 8)],
                const SizedBox(width: 24),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Round icon toggle (grid / list) with a tooltip.
class _IconPill extends StatelessWidget {
  const _IconPill({
    super.key,
    required this.icon,
    required this.label,
    this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;

  /// Null: a button that is not one of a choice.
  final bool? selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final selected = this.selected ?? false;
    return Tooltip(
      message: label,
      // The button says it itself (BUG-402).
      excludeFromSemantics: true,
      child: KFocusable(
        onActivate: onTap,
        radius: 999,
        light: false,
        focusScale: d.focusScaleButton,
        semanticLabel: label,
        selected: this.selected,
        builder: (context, focused) => GlassPillSurface(
          focused: focused,
          selected: selected,
          padding: EdgeInsets.all(d.isTv ? 6 : 7),
          child: Icon(
            icon,
            size: d.type.caption + 6,
            color: GlassPillSurface.foreground(
              focused: focused,
              selected: selected,
            ),
          ),
        ),
      ),
    );
  }
}

/// The round glass button of the phone's library header (DSN-046).
class _OptionsButton extends StatelessWidget {
  const _OptionsButton({required this.active, required this.onTap});

  /// Filters are on: the glyph takes the accent.
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => KPanel(
    borderRadius: BorderRadius.circular(999),
    child: IconButton(
      key: const ValueKey('library-options'),
      tooltip: context.l10n.libraryOptions,
      onPressed: onTap,
      color: active ? KColors.accentSoft : KColors.textPrimary,
      icon: const Icon(CupertinoIcons.line_horizontal_3_decrease),
    ),
  );
}

/// [_OptionsButton] in the bar of a scrolled page: no glass of its own.
class _BarOptionsButton extends StatelessWidget {
  const _BarOptionsButton({required this.active, required this.onTap});

  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const ValueKey('library-options-bar'),
    tooltip: context.l10n.libraryOptions,
    onPressed: onTap,
    color: active ? KColors.accentSoft : KColors.textPrimary,
    icon: const Icon(CupertinoIcons.line_horizontal_3_decrease),
  );
}

/// «12 фильмов» of the picked filters and the way back to all of them.
class _ActiveFilters extends StatelessWidget {
  const _ActiveFilters({
    required this.filter,
    required this.count,
    required this.movies,
    required this.onClear,
  });

  final LibraryFilter filter;
  final int? count;
  final bool movies;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final years = filter.yearMin;
    final words = [
      if (count case final n?)
        movies ? l.libraryMovieCount(n) : l.libraryShowCount(n),
      for (final w in filter.watched)
        switch (w) {
          WatchState.unwatched => l.libraryFilterUnwatched,
          WatchState.inProgress => l.libraryFilterInProgress,
          WatchState.watched => l.libraryFilterWatched,
        },
      ...{for (final g in filter.genres) genreName(l, g)},
      if (years != null) l.libraryDecade(years),
      for (final r in filter.resolutions) _resolutionLabel(r),
      for (final h in filter.hdr) _hdrLabel(h),
    ];
    return Row(
      children: [
        Expanded(
          child: Text(
            words.join(' · '),
            key: const ValueKey('library-active-filters'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: KColors.textSecondary),
          ),
        ),
        const SizedBox(width: 8),
        FilterPill(
          key: const ValueKey('filter-clear'),
          label: l.libraryFilterClear,
          selected: false,
          onTap: onClear,
        ),
      ],
    );
  }
}

/// View, sorting and filters of the phone's library (DSN-046).
class _OptionsSheet extends StatelessWidget {
  const _OptionsSheet({required this.toolbar});

  final _Toolbar toolbar;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final t = toolbar;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      child: Semantics(
        header: true,
        child: Text(text, style: theme.textTheme.titleMedium),
      ),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .78,
      ),
      child: SingleChildScrollView(
        key: const ValueKey('library-options-sheet'),
        padding: EdgeInsets.only(
          bottom: 16 + MediaQuery.paddingOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              child: LiquidTabs(
                tone: LiquidTone.art,
                children: [
                  LiquidTab(
                    key: const ValueKey('layout-grid'),
                    label: l.libraryViewGrid,
                    selected: !t.list,
                    onTap: () => t.onList(false),
                  ),
                  LiquidTab(
                    key: const ValueKey('layout-list'),
                    label: l.libraryViewList,
                    selected: t.list,
                    onTap: () => t.onList(true),
                  ),
                ],
              ),
            ),
            heading(l.librarySortHeading),
            for (final f in _sortDefaults.keys)
              ListTile(
                key: ValueKey('sort-${f.name}'),
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                selected: f == t.sort.field,
                selectedColor: KColors.textPrimary,
                title: Text(
                  toBeginningOfSentenceCase(_sortLabel(l, f)),
                  style: theme.textTheme.bodyLarge?.copyWith(
                    // The chosen one is the brighter one.
                    color: f == t.sort.field
                        ? KColors.textPrimary
                        : KColors.textSecondary,
                    fontWeight: f == t.sort.field ? FontWeight.w600 : null,
                  ),
                ),
                // Picking the current field turns the order around.
                trailing: f == t.sort.field
                    ? Icon(
                        t.sort.descending
                            ? CupertinoIcons.arrow_down
                            : CupertinoIcons.arrow_up,
                        size: 20,
                        semanticLabel: t.sort.descending
                            ? l.librarySortDescending
                            : l.librarySortAscending,
                      )
                    : null,
                onTap: () => t.onSort(
                  f == t.sort.field
                      ? LibrarySort(field: f, descending: !t.sort.descending)
                      : LibrarySort(field: f, descending: _sortDefaults[f]!),
                ),
              ),
            if (t.filters) ...[
              for (final (title, chips) in t.groups(l)) ...[
                heading(title),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Wrap(spacing: 8, runSpacing: 8, children: chips),
                ),
              ],
              if (!t.filter.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 12, 20, 0),
                  child: TextButton(
                    key: const ValueKey('filter-clear-all'),
                    onPressed: () => t.onFilter(const LibraryFilter()),
                    child: Text(l.libraryFilterClear),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Opens the sort menu; picking the current field flips the direction.
class _SortButton extends StatelessWidget {
  const _SortButton({required this.value, required this.onChanged});

  final LibrarySort value;
  final ValueChanged<LibrarySort> onChanged;

  Future<void> _open(BuildContext context) async {
    final l = context.l10n;
    final box = context.findRenderObject()! as RenderBox;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final rect = Rect.fromPoints(
      box.localToGlobal(box.size.bottomLeft(Offset.zero), ancestor: overlay),
      box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay),
    );
    final field = await showMenu<SortField>(
      context: context,
      position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
      items: [
        for (final f in _sortDefaults.keys)
          PopupMenuItem(
            key: ValueKey('sort-${f.name}'),
            value: f,
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: f == value.field
                      ? Icon(
                          value.descending
                              ? Icons.arrow_downward
                              : Icons.arrow_upward,
                          size: 18,
                        )
                      : null,
                ),
                Text(_sortLabel(l, f)),
              ],
            ),
          ),
      ],
    );
    if (field == null) return;
    onChanged(
      field == value.field
          ? LibrarySort(field: field, descending: !value.descending)
          : LibrarySort(field: field, descending: _sortDefaults[field]!),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Builder(
      builder: (context) => FilterPill(
        key: const ValueKey('sort-button'),
        icon: value.descending ? Icons.arrow_downward : Icons.arrow_upward,
        label: l.librarySort(_sortLabel(l, value.field)),
        semanticLabel: l.librarySort(
          '${_sortLabel(l, value.field)}, '
          '${value.descending ? l.librarySortDescending : l.librarySortAscending}',
        ),
        // A button, not an active filter: the accent stays for the picked
        // filters and tabs (DSN-028: one main accent per screen).
        selected: false,
        onTap: () => _open(context),
      ),
    );
  }
}

/// Watch marks (UI-037: a movie's bar and «◐»/«✓», a show's count of
/// unwatched episodes or «✓»), «?» of the review inbox and the "new" label
/// over a poster.
class _PosterBadges extends StatelessWidget {
  const _PosterBadges({
    required this.item,
    required this.library,
    this.badge,
    this.isNew = false,
  });

  final LibraryItem item;
  final Library library;
  final ItemBadge? badge;
  final bool isNew;

  @override
  Widget build(BuildContext context) {
    final b = badge;
    final state = _watchArt(b?.state);
    final review = ReviewItemIds.maybeOf(context);
    Widget marks(int? left) => PosterWatchMarks(
      itemId: item.id,
      state: state,
      fraction: b?.progress,
      episodesLeft: left,
    );
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (item.kind == ItemKind.show && state != WatchArt.watched)
            ShowUnwatchedBuilder(
              library: library,
              showId: item.id,
              builder: (context, left) => marks(left),
            )
          else
            marks(null),
          Positioned(
            left: 6,
            top: 6,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // The sign of a title out of reach is in this corner.
                ReachBuilder(
                  id: item.id,
                  builder: (context, away) =>
                      SizedBox(width: away ? reachMarkRoom(context) : 0),
                ),
                if (review != null)
                  ValueListenableBuilder<Set<String>>(
                    valueListenable: review,
                    builder: (context, ids, _) => ids.contains(item.id)
                        ? Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: ReviewMark(
                              key: ValueKey('badge-review-${item.id}'),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                if (isNew) _NewLabel(key: ValueKey('badge-new-${item.id}')),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

WatchArt _watchArt(WatchState? s) => switch (s) {
  WatchState.watched => WatchArt.watched,
  WatchState.inProgress => WatchArt.started,
  WatchState.unwatched || null => WatchArt.unwatched,
};

class _NewLabel extends StatelessWidget {
  const _NewLabel({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    decoration: BoxDecoration(
      // DSN-051: the accent means «act» or «selected»; «New» is news,
      // a quiet neutral tag (color.md).
      // On a dark veil it reads on a white poster too.
      color: KColors.sunken.withValues(alpha: .62),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Text(
      context.l10n.libraryBadgeNew,
      // A tag on the art, not text to read: it must not cover the poster.
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: KColors.onArt,
        fontSize: KDensity.of(context).type.caption2 - 1,
        fontWeight: FontWeight.w700,
        height: 1.25,
      ),
    ),
  );
}

class _StateMark extends StatelessWidget {
  const _StateMark({super.key, required this.state});

  final WatchState state;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final watched = state == WatchState.watched;
    return Semantics(
      label: watched ? l.libraryFilterWatched : l.libraryFilterInProgress,
      child: WatchMark(state: _watchArt(state)),
    );
  }
}

/// A poster whose page is still being read.
class _WaitingPoster extends StatelessWidget {
  const _WaitingPoster();

  @override
  Widget build(BuildContext context) => const Align(
    alignment: Alignment.topCenter,
    child: ExcludeSemantics(
      child: WaitingCard(aspect: 2 / 3, captioned: false),
    ),
  );
}

/// The same for a [_ListRow].
class _WaitingListRow extends StatelessWidget {
  const _WaitingListRow();

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 10, 6, 10),
        child: Row(
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: WaitingShape(radius: d.cardRadius / 2),
            ),
            const SizedBox(width: 14),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                WaitingLine(width: 190, style: theme.titleMedium),
                WaitingLine(width: 110, style: theme.labelMedium),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A row of the list mode: small poster, title, year and runtime, badges.
class _ListRow extends StatelessWidget {
  const _ListRow({
    super.key,
    required this.item,
    required this.badge,
    required this.isNew,
    required this.onTap,
    required this.onContextMenu,
    required this.onHighlight,
  });

  final LibraryItem item;
  final ItemBadge? badge;
  final bool isNew;
  final ValueChanged<bool> onHighlight;
  final VoidCallback onTap;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final b = badge;
    final meta = [
      if (item.year != null) '${item.year}',
      formatRuntime(l, item.durationMs),
    ].where((s) => s.isNotEmpty).join('  ·  ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: ReachBuilder(
        id: item.id,
        builder: (context, off) => KFocusable(
          onActivate: onTap,
          onContextMenu: onContextMenu,
          onHighlightChange: onHighlight,
          focusScale: d.focusScaleButton,
          light: false,
          // What the poster of the grid says too.
          semanticLabel: [
            item.title,
            if (off) l.outOfReachMark,
            if (b?.progress case final p? when p >= .005)
              l.watchedPercent((p * 100).round()),
          ].join(', '),
          builder: (context, focused) => AnimatedContainer(
            duration: KMotion.focus,
            decoration: BoxDecoration(
              color: focused ? KColors.hover : Colors.transparent,
              borderRadius: BorderRadius.circular(d.controlRadius),
            ),
            padding: const EdgeInsets.all(6),
            child: Row(
              children: [
                AspectRatio(
                  aspectRatio: 2 / 3,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(d.cardRadius / 2),
                    // UI-068: a watched title's poster is muted.
                    // UI-085: and has no colour while its server is off.
                    child: ReachBuilder(
                      id: item.id,
                      builder: (context, away) => TvShade(
                        focused: focused,
                        child: ReachArt(
                          away: away,
                          child: WatchedDim(
                            watched: b?.state == WatchState.watched,
                            highlighted: focused,
                            child: PosterArt(item: item),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      if (meta.isNotEmpty)
                        Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      if (b?.progress case final p?) ...[
                        const SizedBox(height: 6),
                        SizedBox(
                          width: 120,
                          child: LiveProgress(
                            itemId: item.id,
                            builder: (context, live) => KProgressBar(
                              key: ValueKey('badge-progress-${item.id}'),
                              value: live?.fraction ?? p,
                              height: 3,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (isNew) ...[
                  const SizedBox(width: 8),
                  _NewLabel(key: ValueKey('badge-new-${item.id}')),
                ],
                if (b != null && b.progress == null) ...[
                  const SizedBox(width: 8),
                  _StateMark(
                    key: ValueKey('badge-${b.state.name}-${item.id}'),
                    state: b.state,
                  ),
                ],
                const SizedBox(width: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Movies / TV Shows switch under the phone Library tab.
class _LibraryKindSwitch extends StatelessWidget {
  const _LibraryKindSwitch({required this.movies});

  final bool movies;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final shell = context.findAncestorStateOfType<AppShellState>();
    return FocusTraversalGroup(
      // BUG-218: large text makes it as wide as the screen, not wider.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        // UI-073: one segmented control, as the seasons of a show.
        child: LiquidTabs(
          glassKey: const ValueKey('library-kind'),
          tone: LiquidTone.art,
          children: [
            LiquidTab(
              label: l.navMovies,
              selected: movies,
              onTap: () => shell?.select(Section.movies),
            ),
            LiquidTab(
              label: l.navShows,
              selected: !movies,
              onTap: () => shell?.select(Section.shows),
            ),
          ],
        ),
      ),
    );
  }
}

/// The banner of Movies and TV Shows (BUG-203): the chosen title, wide.
class _LibraryBanner extends StatelessWidget {
  const _LibraryBanner({
    required this.item,
    required this.height,
    required this.chosen,
  });

  final LibraryItem item;
  final double height;

  /// By the user, so its trailer may play.
  final bool chosen;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final show = item.kind == ItemKind.show;
    final overview = item.overview;
    return TitleBanner(
      key: const ValueKey('library-banner'),
      item: item,
      height: height,
      top: d.safeTop(context),
      bottom: d.isTv ? 10 : 24,
      trailer: chosen,
      onTap: () => openItem(context, item),
      actions: [
        // A TV plays from the page of the title: on the way up to a button
        // here the remote would choose other posters.
        if (!d.isTv) ...[
          KButton(
            key: const ValueKey('library-banner-play'),
            label: show ? l.homeEpisodes : l.commonPlay,
            icon: show ? Icons.list : Icons.play_arrow_rounded,
            primary: true,
            lens: true,
            onPressed: () =>
                show ? openItem(context, item) : playVideo(context, item),
          ),
          if (!show)
            KButton(
              key: const ValueKey('library-banner-details'),
              label: l.homeDetails,
              icon: Icons.info_outline,
              tall: true,
              onPressed: () => openItem(context, item),
            ),
        ],
      ],
      child: TitleFactsBuilder(
        item: item,
        builder: (context, facts) => AnimatedSwitcher(
          duration: PaMotion.of(context).fast,
          child: Column(
            key: ValueKey('library-banner-${item.id}'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BannerTitle(item: item, facts: facts),
              const SizedBox(height: 6),
              BannerFacts(item: item, facts: facts),
              if (overview != null && overview.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  overview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: textOnHero),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
