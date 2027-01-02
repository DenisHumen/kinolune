// SPDX-License-Identifier: MPL-2.0
//
// Search (UI-011, 01 §1.5; one search for everything — UI-045): as-you-type
// search over movies, shows, episodes, music (artists, albums, tracks),
// audiobooks, personal media of the libraries that are open now and Twitch
// channels, in groups with «Все»; recent searches per profile. Keyboard and
// remote: ↓ leaves the field for the results, the arrows move between them,
// OK / Enter opens one, Esc clears the field first and then goes back;
// Ctrl/Cmd+K or «/» anywhere opens Search (app_shell.dart). On a TV, a
// voice button (the system recognizer, voice_input.dart) and «Ввести с
// телефона» (UI-027) sit next to the field.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent, PaWaiting;

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/library_queries.dart' show ItemBadge, WatchState;
import '../personal/personal_screen.dart' show PersonalLibraryScreen;
import '../platform/voice_input.dart';
import '../services/app_services.dart';
import '../shell/app_shell.dart' show AppShellState;
import '../shell/section_active.dart';
import '../theme/kinolune_theme.dart';
import '../twitch/twitch_models.dart' show TwitchChannel;
import '../tv_mode/keyboard/tv_keyboard.dart'
    show TvKeyboard, TvKeyboardPanel, TvKeyboardPlace;
import '../widgets/cards.dart';
import '../widgets/local_pictures.dart';
import '../widgets/watched_dim.dart' show WatchedEpisodeBuilder;
import '../widgets/focusable.dart';
import '../widgets/format.dart';
import 'audiobooks/audiobooks_screen.dart' show BookCard, openAudiobook;
import '../widgets/glass_pill.dart';
import '../widgets/named_field.dart';
import '../widgets/type_to_search.dart';
import '../widgets/waiting.dart';
import '../widgets/work_page.dart' show WorkWaiting;
import 'music/album_menu.dart' show showAlbumMenu;
import 'music/music_pages.dart' show openAlbum, openArtist, showTrackMenu;
import 'music/music_widgets.dart'
    show ArtistCard, TrackTile, albumArtist, albumRowHeight, albumTitle;
import 'detail_sections.dart' show PersonPhoto;
import 'playback.dart';
import 'routes.dart';
import 'search_model.dart';
import 'search_seasons.dart';
import 'search_sources.dart';
import 'search_start.dart';
import 'titled_page.dart';
import 'twitch_screen.dart' show ChannelTile;

/// The title of a result group.
String searchSectionTitle(AppLocalizations l, SearchSection s) => switch (s) {
  SearchSection.movies => l.navMovies,
  SearchSection.shows => l.navShows,
  SearchSection.people => l.searchGroupPeople,
  SearchSection.episodes => l.searchEpisodes,
  SearchSection.artists => l.musicSectionArtists,
  SearchSection.albums => l.musicSectionAlbums,
  SearchSection.tracks => l.musicSectionTracks,
  SearchSection.audiobooks => l.searchGroupAudiobooks,
  SearchSection.personal => l.searchGroupPersonal,
  SearchSection.channels => l.searchGroupChannels,
};

/// What a TV shows alone of all that is found (DSN-070).
enum SearchKind {
  movies({SearchSection.movies}),
  shows({SearchSection.shows, SearchSection.episodes}),
  people({SearchSection.people}),
  music({SearchSection.artists, SearchSection.albums, SearchSection.tracks});

  const SearchKind(this.sections);

  final Set<SearchSection> sections;

  String title(AppLocalizations l) => switch (this) {
    movies => l.navMovies,
    shows => l.navShows,
    people => l.searchGroupPeople,
    music => l.navMusic,
  };
}

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, this.initialQuery = ''});

  final String initialQuery;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final _text = TextEditingController(text: widget.initialQuery);
  final _field = FocusNode(debugLabel: 'search-field');
  UnifiedSearch? _search;
  SearchHistory? _history;
  MusicSearchIndex? _music;
  ValueNotifier<int>? _focusRequests;
  LibraryTicks? _ticks;

  /// The library changed while the results were not on screen.
  bool _stale = false;

  /// Tickers are off in a hidden section and under a page or a player that
  /// covers this one: a film saves its place every couple of seconds.
  bool _seen = true;

  /// The TV can listen (a system speech recognizer).
  bool _voice = false;
  final _speak = FocusNode(debugLabel: 'search voice');

  bool _shown = false;

  /// Null: everything.
  SearchKind? _kind;

  /// The title and the field, and the room they take over the banner.
  final _head = GlobalKey();
  final _bestPlay = FocusNode(debugLabel: 'search-best-play');
  double _headHeight = 130;

  void _measureHead(Duration _) {
    if (!mounted) return;
    final box = _head.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final h = box.size.height;
    if ((h - _headHeight).abs() > .5) setState(() => _headHeight = h);
  }

  /// The title the results are about, once something is typed.
  LibraryItem? _best(UnifiedSearch search) =>
      _text.text.trim().isEmpty ? null : bestMatch(search.groups, search.query);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(_measureHead);
    HardwareKeyboard.instance.addHandler(_typeToSearch);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The shell keeps Search alive while hidden, so `autofocus` fired once,
    // before the tab was opened: focus the field each time it is shown.
    final shown = SectionActive.of(context);
    if (shown && !_shown && KDensity.of(context).isDesktop) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && SectionActive.of(context)) _field.requestFocus();
      });
    }
    _shown = shown;
    _seen = shown && TickerMode.valuesOf(context).enabled;
    if (_seen && _stale) _libraryChanged();
    // Ctrl/Cmd+K, «/» and the menu ask for the field (UI-045).
    final requests = context
        .findAncestorStateOfType<AppShellState>()
        ?.searchFocusRequests;
    if (!identical(requests, _focusRequests)) {
      _focusRequests?.removeListener(_onFocusRequest);
      _focusRequests = requests?..addListener(_onFocusRequest);
    }
    if (_search != null) return;
    final services = Services.of(context);
    _music = MusicSearchIndex(libraryMusic(services.library));
    _search = UnifiedSearch(searchSources(services, music: _music));
    _history = SearchHistory(
      services.preferences,
      key: services.profileControl.searchHistoryKey,
    )..load();
    _ticks = LibraryTicks(services.libraryChanges(), _libraryChanged);
    if (widget.initialQuery.trim().isNotEmpty) {
      _search!.submit(widget.initialQuery);
      _whenFound();
    }
    if (KDensity.of(context).isTv) {
      VoiceInput.instance.available().then((v) {
        if (mounted && v != _voice) setState(() => _voice = v);
      });
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_typeToSearch);
    _focusRequests?.removeListener(_onFocusRequest);
    _ticks?.dispose();
    _search?.dispose();
    _history?.dispose();
    _music?.dispose();
    _text.dispose();
    _field.dispose();
    _speak.dispose();
    _bestPlay.dispose();
    super.dispose();
  }

  void _onFocusRequest() {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _field.requestFocus();
    });
  }

  /// BUG-343: typing with the focus on a result or a recent query goes on in
  /// the field, as on the tabs of the library.
  bool _typeToSearch(KeyEvent e) {
    if (!mounted || _field.hasFocus) return false;
    final ch = typedForSearch(context, e);
    if (ch == null) return false;
    _setText(_text.text + ch);
    // On a computer a field selects its text when it gets the focus: the
    // next letter would replace this one (BUG-332).
    void caretToEnd() {
      _field.removeListener(caretToEnd);
      if (_field.hasFocus) _setText(_text.text);
    }

    _field
      ..addListener(caretToEnd)
      ..requestFocus();
    _search!.update(_text.text);
    return true;
  }

  void _setText(String q) {
    _text.value = TextEditingValue(
      text: q,
      selection: TextSelection.collapsed(offset: q.length),
    );
  }

  void _clear() {
    _setText('');
    _search!.update('');
    _field.requestFocus();
  }

  void _submit(String q) {
    if (q.trim().isNotEmpty) _whenFound();
    _search!.submit(q);
    _history!.add(q);
  }

  void _fromHistory(String q) {
    _setText(q);
    _submit(q);
  }

  /// Found titles come and go with the library.
  void _libraryChanged() {
    final search = _search;
    if (!mounted || search == null) return;
    _stale = !_seen;
    if (_stale) return;
    // What is being searched now may have missed the change.
    search.busy ? _ticks?.again() : unawaited(search.refresh());
  }

  /// What is shown may have changed: the same query once more.
  void _again() {
    final search = _search;
    if (mounted && search != null && search.query.isNotEmpty && !search.busy) {
      unawaited(search.submit(search.query));
    }
  }

  /// Opens a result and remembers the query that found it.
  void _open(VoidCallback open) {
    _history!.add(_text.text);
    _putKeyboardAway();
    open();
  }

  /// BUG-219: the field would take the focus, and the keyboard, back on the
  /// way back from the page that opens. A computer keeps both.
  void _putKeyboardAway() {
    if (KDensity.of(context).isPhone) _field.unfocus();
  }

  /// The list with the focus is gone. On a phone the field would bring the
  /// keyboard.
  void _toField() {
    if (!KDensity.of(context).isPhone) _field.requestFocus();
  }

  /// Voice search on the TV: the system listening screen, then the text
  /// goes into the field and is searched.
  Future<void> _listen() async {
    final l = context.l10n;
    final language = Localizations.localeOf(context).toLanguageTag();
    final String? text;
    try {
      text = await VoiceInput.instance.listen(
        language: language,
        prompt: l.searchVoicePrompt,
      );
    } on VoiceFailure catch (e) {
      if (!mounted) return;
      // Once more is one press away.
      _speak.requestFocus();
      ScaffoldMessenger.maybeOf(context)
        ?..removeCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(switch (e) {
              VoiceFailure.notHeard => l.tvNotHeard,
              VoiceFailure.microphone => l.tvMicDenied,
              VoiceFailure.failed => l.searchVoiceFailed,
            }),
          ),
        );
      return;
    }
    if (!mounted || text == null) return;
    _setText(text);
    _submit(text);
  }

  /// «Ввести с телефона» (UI-027): the focused field asks the paired
  /// phones for the text.
  void _fromPhone() => _field.requestFocus();

  bool _phoneInput(AppServices services) =>
      services.sync.available && services.sync.paired;

  void _seeAll(SearchSection section) {
    final query = _search!.query;
    _history!.add(query);
    _putKeyboardAway();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchAllScreen(
          section: section,
          query: query,
          load: () => _search!.all(section, query),
        ),
      ),
    );
  }

  /// The field would move the caret; it is left for the first result: the
  /// main button of the best match, not whatever is under the middle of the
  /// field.
  void _toResults() {
    if (_bestPlay.context?.mounted ?? false) {
      _bestPlay.requestFocus();
    } else if (_field.hasFocus) {
      _field.focusInDirection(TraversalDirection.down);
    } else {
      (_firstUnderField() ?? _field).requestFocus();
    }
  }

  FocusNode? _firstUnderField() {
    final under = [
      ...?_field.enclosingScope?.traversalDescendants.where(
        (n) =>
            n is! FocusScopeNode &&
            (n.context?.mounted ?? false) &&
            !n.rect.isEmpty &&
            n.rect.top >= _field.rect.bottom,
      ),
    ];
    if (under.isEmpty) return null;
    return under.reduce((a, b) {
      final dy = a.rect.top - b.rect.top;
      if (dy.abs() > 1) return dy < 0 ? a : b;
      return a.rect.left <= b.rect.left ? a : b;
    });
  }

  /// BUG-670, BUG-673: a TV takes the remote to what is found: a query from
  /// the system, the search key of the keyboard, a recent query and a voice
  /// left it on nothing, and the first press led to «Clear».
  void _whenFound() {
    if (!KDensity.of(context).isTv) return;
    _search!
      ..removeListener(_toFirstResults)
      ..addListener(_toFirstResults);
  }

  void _toFirstResults() {
    final search = _search!;
    if (search.groups.isEmpty && search.busy) return;
    search.removeListener(_toFirstResults);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
      if (SectionActive.of(context)) _toResults();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  KeyEventResult _fieldKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && _text.text.isNotEmpty) {
      _clear();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _toResults();
      return KeyEventResult.handled;
    }
    final sel = _text.selection;
    if (key == LogicalKeyboardKey.arrowRight &&
        KDensity.of(context).isTv &&
        sel.isCollapsed &&
        sel.baseOffset >= _text.text.length) {
      // The caret is at the end: on to the voice and phone buttons.
      return _field.focusInDirection(TraversalDirection.right)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // Only a computer in the TV mode has our keys on the screen.
    final keys = TvKeyboard.current.value;
    if (keys == null || !KDensity.of(context).isTv) {
      return _page(context, typing: false);
    }
    return ListenableBuilder(
      listenable: keys,
      builder: (context, _) => _page(
        context,
        typing: identical(keys.field?.state.widget.focusNode, _field),
      ),
    );
  }

  /// [typing]: the keys take the lower half of the screen. What is found is
  /// one row over them, without the title and the picture (DSN-070).
  Widget _page(BuildContext context, {required bool typing}) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final search = _search!;
    final services = Services.of(context);
    final phone = d.isTv && _phoneInput(services);

    // Half the field's height: a capsule (a larger radius makes the
    // outline's arcs fall apart).
    OutlineInputBorder capsule(BorderSide side) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(d.isTv ? 32 : 28),
      borderSide: side,
    );
    final field = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _fieldKey,
      child: TvKeyboardPlace(
        // The whole page is back before the focus goes to it.
        onLeave: () => WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _toResults();
        }),
        child: ListenableBuilder(
          listenable: Listenable.merge([_text, search]),
          // DSN-030: a big capsule; the theme's translucent fill and the
          // light-accent focus rim (UI-021) keep the text legible on the
          // page light.
          builder: (context, _) => NamedField(
            name: l.searchHint,
            controller: _text,
            child: TextField(
              autocorrect: false,
              controller: _text,
              focusNode: _field,
              autofocus: d.isDesktop,
              onChanged: search.update,
              onSubmitted: _submit,
              textInputAction: TextInputAction.search,
              style: Theme.of(context).textTheme.bodyLarge,
              decoration: InputDecoration(
                // Over the picture of the best match: dark enough for the words
                // on a white sky.
                fillColor: _best(search) == null
                    ? null
                    : KColors.bgBase.withValues(alpha: .66),
                border: capsule(BorderSide.none),
                enabledBorder: capsule(BorderSide.none),
                focusedBorder: capsule(
                  BorderSide(color: KColors.accentSoft, width: 2),
                ),
                contentPadding: EdgeInsetsDirectional.fromSTEB(
                  0,
                  d.isTv ? 18 : 16,
                  // Clear of the round end.
                  24,
                  d.isTv ? 18 : 16,
                ),
                prefixIcon: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 14, end: 6),
                  child: Icon(Icons.search, color: KColors.textSecondary),
                ),
                // A phone has no room for the whole list of kinds.
                hintText: d.isCompact(context)
                    ? l.searchHintShort
                    : l.searchHint,
                suffixIcon: _text.text.isEmpty
                    ? null
                    : Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: IconButton(
                          tooltip: l.commonClear,
                          onPressed: _clear,
                          icon: const Icon(Icons.close),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );

    return ListView(
      clipBehavior: Clip.none,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      // Also when a few results fit: the pull puts the keyboard away.
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(bottom: d.bottomOf(context) + 90),
      children: [
        // The picture of the best match runs from the top of the page, behind
        // the title and the field, which stay where they are (DSN-054).
        Stack(
          clipBehavior: Clip.none,
          // As wide as the page, whatever is in it.
          fit: StackFit.passthrough,
          children: [
            ListenableBuilder(
              listenable: search,
              builder: (context, _) => switch (typing ? null : _best(search)) {
                null => const SizedBox(width: double.infinity),
                // Apart from the field over it: a screen reader took the
                // name of the title for a part of the field.
                final best => Semantics(
                  container: true,
                  explicitChildNodes: true,
                  child: BestMatchBanner(
                    item: best,
                    top: _headHeight,
                    remember: _open,
                    playFocus: _bestPlay,
                  ),
                ),
              },
            ),
            NotificationListener<SizeChangedLayoutNotification>(
              onNotification: (_) {
                WidgetsBinding.instance.addPostFrameCallback(_measureHead);
                return true;
              },
              child: SizeChangedLayoutNotifier(
                child: Column(
                  key: _head,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (typing)
                      SizedBox(height: d.safeTop(context))
                    else
                      PageTitle(l.navSearch, onPicture: true),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        d.pageInsets.left,
                        0,
                        d.pageInsets.right,
                        typing ? 12 : 24,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            // A line to read on a computer; a touch screen has the width
                            // of its page.
                            maxWidth: d.isTv
                                ? 960
                                : d.isDesktop
                                ? _fieldWidth
                                : double.infinity,
                          ),
                          child: !(_voice && d.isTv) && !phone
                              ? field
                              : Row(
                                  children: [
                                    Expanded(child: field),
                                    if (_voice && d.isTv) ...[
                                      const SizedBox(width: 12),
                                      KButton(
                                        key: const ValueKey('search-voice'),
                                        focusNode: _speak,
                                        label: l.searchVoice,
                                        icon: Icons.mic,
                                        onPressed: _listen,
                                      ),
                                    ],
                                    if (phone) ...[
                                      const SizedBox(width: 12),
                                      KButton(
                                        key: const ValueKey('search-phone'),
                                        label: l.searchFromPhone,
                                        icon: Icons.smartphone,
                                        onPressed: _fromPhone,
                                      ),
                                    ],
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        ListenableBuilder(
          listenable: Listenable.merge([search, _history!]),
          builder: (context, _) => typing && _text.text.trim().isNotEmpty
              ? _FoundWhileTyping(search: search, remember: _open)
              : _body(context, search),
        ),
      ],
    );
  }

  /// What the page says about a search without results stands under the middle of
  /// the field: on a computer the field is a line at the start of the page,
  /// and the middle of the window would be a second axis (DSN-053).
  Widget _underField({required double height, required Widget child}) {
    final d = KDensity.of(context);
    final box = SizedBox(height: height, child: child);
    if (!d.isDesktop) return box;
    return Padding(
      padding: d.pageSides,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: SizedBox(width: _fieldWidth, child: box),
      ),
    );
  }

  /// A line to read on a computer.
  static const _fieldWidth = 720.0;

  Widget _body(BuildContext context, UnifiedSearch search) {
    final l = context.l10n;
    if (_text.text.trim().isEmpty) {
      final history = _history!.value;
      return SearchStart(
        history: history.isEmpty
            ? null
            : _HistoryList(
                entries: history,
                onPick: _fromHistory,
                onRemove: _history!.remove,
                onClear: () {
                  _history!.clear();
                  _toField();
                },
                onEmpty: _toField,
              ),
        // Nothing else on the page: in its middle (DSN-054).
        empty: SizedBox(
          height: 320,
          child: EmptyState(
            icon: Icons.search,
            picture: const PaCrescent(size: 132),
            title: l.searchPromptTitle,
            message: l.searchPromptMessage,
          ),
        ),
      );
    }
    // A library on a slow disk or a server far away.
    if (search.busy && search.groups.isEmpty) {
      return const WaitingRows(key: ValueKey('search-waiting'));
    }
    if (search.error != null) {
      return _underField(
        height: 300,
        child: EmptyState(
          key: const ValueKey('search-error'),
          icon: Icons.error_outline,
          title: l.searchFailed,
          action: KButton(
            key: const ValueKey('search-retry'),
            icon: Icons.refresh_rounded,
            label: l.commonScreenErrorRetry,
            onPressed: () => search.update(_text.text),
          ),
        ),
      );
    }
    if (search.isEmptyResult) {
      return NothingFound(query: search.query);
    }
    final d = KDensity.of(context);
    final best = _best(search);
    final kinds = [
      if (d.isTv)
        for (final k in SearchKind.values)
          if (search.groups.any((g) => k.sections.contains(g.section))) k,
    ];
    // Other words may find nothing of the chosen kind.
    final kind = kinds.length > 1 && kinds.contains(_kind) ? _kind : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (kinds.length > 1)
          Padding(
            padding: d.pageSides.copyWith(bottom: 16),
            child: FocusTraversalGroup(
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final k in [null, ...kinds])
                    FilterPill(
                      key: ValueKey('search-kind-${k?.name ?? 'all'}'),
                      label: k?.title(l) ?? l.libraryFilterAll,
                      selected: k == kind,
                      onTap: () => setState(() => _kind = k),
                    ),
                ],
              ),
            ),
          ),
        for (final g in search.groups.where(
          (g) => kind == null || kind.sections.contains(g.section),
        ))
          // One film found is the banner itself, not a row of one under it.
          if (kind != null ||
              best == null ||
              g.items.length > 1 ||
              g.items.first != best)
            Arriving(
              key: ValueKey('search-${g.section.name}'),
              child: Padding(
                padding: EdgeInsets.only(bottom: d.rowGap),
                child: SearchGroupView(
                  hits: g,
                  remember: _open,
                  onSeeAll: g.more ? () => _seeAll(g.section) : null,
                ),
              ),
            ),
      ],
    );
  }
}

/// The best of what is found, in one row over the keys of a TV.
class _FoundWhileTyping extends StatelessWidget {
  const _FoundWhileTyping({required this.search, required this.remember});

  final UnifiedSearch search;
  final void Function(VoidCallback open) remember;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    if (search.isEmptyResult) {
      return Padding(
        padding: d.pageSides,
        child: Text(
          context.l10n.searchNoResults(search.query),
          style: Theme.of(context).textTheme.titleMedium,
        ),
      );
    }
    final hits = [
      for (final g in search.groups)
        if (g.section == SearchSection.movies ||
            g.section == SearchSection.shows)
          for (final i in g.items)
            if (i is LibraryItem) i,
    ];
    // What is left between the field and the keys; the caption takes its
    // part of it.
    final size = MediaQuery.sizeOf(context);
    final caption = cardCaptionHeight(d, MediaQuery.textScalerOf(context));
    final room =
        size.height -
        TvKeyboardPanel.heightOn(size) -
        d.safeTop(context) -
        70 -
        caption;
    const gap = 20.0;
    final width = math.min(d.landscapeWidth, room * 16 / 9);
    final wide = size.width - d.pageInsets.horizontal;
    // A large interface leaves no room for pictures: the names alone.
    if (width < 96) {
      return Padding(
        key: const ValueKey('search-while-typing'),
        padding: d.pageSides,
        child: Text(
          hits.take(6).map((i) => i.title).join('  ·  '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
      );
    }
    final shown = hits.take(((wide + gap) / (width + gap)).floor()).toList();
    return Padding(
      key: const ValueKey('search-while-typing'),
      padding: d.pageSides,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (n, i) in shown.indexed) ...[
            if (n > 0) const SizedBox(width: gap),
            LandscapeCard(
              width: width,
              seed: i.id,
              itemId: i.id,
              imageUrl: i.backdropUrl ?? posterOf(context, i),
              title: i.title,
              subtitle: i.year?.toString() ?? '',
              onTap: () => remember(() => openItem(context, i)),
              onContextMenu: (p) => _menu(context, i, p),
            ),
          ],
        ],
      ),
    );
  }
}

/// Whether a group is a list of rows rather than a row of cards.
bool _isList(SearchSection s) =>
    s == SearchSection.tracks ||
    s == SearchSection.personal ||
    s == SearchSection.channels;

Future<void> _openEpisode(BuildContext context, LibraryItem e) async {
  final library = Services.of(context).library;
  final showId = e.showId;
  final show = showId == null ? null : await library.item(showId);
  if (!context.mounted) return;
  openItem(context, e, show: show);
}

/// The menu of a found film, show or episode, as in the library (BUG-649).
Future<void> _menu(
  BuildContext context,
  LibraryItem item,
  Offset at, {
  ItemBadge? badge,
}) async {
  // The menu may take the item away (deleted, moved to «Личное»), and its
  // card with [context].
  final screen = context.findAncestorStateOfType<_SearchScreenState>();
  final all = context.findAncestorStateOfType<_SearchAllScreenState>();
  await searchCardMenu(context, item, at, badge: badge);
  screen?._again();
  all?._again();
}

/// The card of result [i] of [h] (sections that are rows of cards).
Widget _card(
  BuildContext context,
  SearchHits h,
  int i,
  void Function(VoidCallback open) remember, {
  double? width,
}) {
  final d = KDensity.of(context);
  final l = context.l10n;
  final item = h.items[i];
  final key = ValueKey('search-${h.section.name}-$i');
  switch (h.section) {
    case SearchSection.movies || SearchSection.shows:
      if (item is SeasonHit) {
        return SeasonCard(
          key: ValueKey('search-${item.show.id}-s${item.season}'),
          hit: item,
          width: width ?? d.posterWidth,
          onTap: () => remember(() => openSeason(context, item)),
        );
      }
      final it = item as LibraryItem;
      return PosterCard(
        key: ValueKey('search-${it.id}'),
        item: it,
        width: width ?? d.posterWidth,
        onTap: () => remember(() => openItem(context, it)),
        onContextMenu: (p) => _menu(context, it, p),
      );
    case SearchSection.people:
      final p = item as LibraryPerson;
      return PersonCard(
        key: key,
        person: p,
        width: width ?? d.albumWidth,
        onTap: () => remember(
          () =>
              personOpener(context)
                  ?.call(CreditPerson(name: p.name, photoUrl: p.photoUrl)),
        ),
      );
    case SearchSection.episodes:
      final e = item as LibraryItem;
      return WatchedEpisodeBuilder(
        key: ValueKey('search-${e.id}'),
        id: e.id,
        builder: (context, watched) => LandscapeCard(
          width: width ?? d.landscapeWidth,
          seed: e.id,
          itemId: e.id,
          imageUrl: e.backdropUrl ?? posterOf(context, e),
          title: e.title,
          subtitle: episodeCode(l, e),
          watched: watched,
          onTap: () => remember(() => _openEpisode(context, e)),
          onContextMenu: (p) => _menu(
            context,
            e,
            p,
            badge: watched ? const ItemBadge(WatchState.watched) : null,
          ),
        ),
      );
    case SearchSection.artists:
      final a = item as MusicArtist;
      return ArtistCard(
        key: key,
        width: width ?? d.albumWidth,
        artist: a,
        onTap: () => remember(() => openArtist(context, h.music!, a)),
      );
    case SearchSection.albums:
      final a = item as MusicAlbum;
      return AlbumCard(
        key: key,
        width: width ?? d.albumWidth,
        seed: a.artSeed,
        artUrl: coverOf(context, a.artItem, a.artUrl),
        title: albumTitle(l, a),
        subtitle: albumArtist(l, a),
        onTap: () => remember(() => openAlbum(context, h.music!, a)),
        onContextMenu: (at) =>
            showAlbumMenu(context, h.music!, a, position: at),
      );
    case SearchSection.audiobooks:
      final b = item as Audiobook;
      return BookCard(
        key: key,
        book: b,
        width: width ?? d.albumWidth,
        onTap: () => remember(() => openAudiobook(context, b)),
      );
    case SearchSection.tracks ||
        SearchSection.personal ||
        SearchSection.channels:
      return _tile(context, h, i, remember);
  }
}

/// The row of result [i] of [h] (sections that are lists).
Widget _tile(
  BuildContext context,
  SearchHits h,
  int i,
  void Function(VoidCallback open) remember,
) {
  final item = h.items[i];
  switch (h.section) {
    case SearchSection.tracks:
      final tracks = h.items.cast<LibraryItem>();
      return TrackTile(
        key: ValueKey('search-${tracks[i].id}'),
        track: tracks[i],
        showArt: true,
        onTap: () => remember(() => playTracks(context, tracks, i)),
        // BUG-739: the menu of the lists of the music.
        onContextMenu: (at) => showTrackMenu(
          context,
          libraryMusic(Services.read(context).library),
          MusicTrack.fromItem(tracks[i]),
          position: at,
        ),
      );
    case SearchSection.personal:
      final hit = item as PersonalHit;
      return _PersonalTile(
        key: ValueKey('search-personal-${hit.library.id}-${hit.video.fileId}'),
        hit: hit,
        onTap: () => remember(
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => PersonalLibraryScreen(library: hit.library),
            ),
          ),
        ),
      );
    case SearchSection.channels:
      final c = item as TwitchChannel;
      return ChannelTile(
        key: ValueKey('search-channel-${c.login}'),
        channel: c,
      );
    case _:
      return _card(context, h, i, remember);
  }
}

/// Height of a row of cards of [s].
double _rowHeight(KDensity d, SearchSection s, TextScaler scaler) {
  final extra = d.isTv ? 12.0 : 6.0;
  return switch (s) {
    SearchSection.movies || SearchSection.shows =>
      d.posterWidth * 1.5 + cardCaptionHeight(d, scaler) + extra,
    SearchSection.episodes =>
      d.landscapeWidth * 9 / 16 + cardCaptionHeight(d, scaler) + extra,
    _ => albumRowHeight(d, scaler),
  };
}

/// Width of a card of [s].
double _cardWidth(KDensity d, SearchSection s) => switch (s) {
  SearchSection.movies || SearchSection.shows => d.posterWidth,
  SearchSection.episodes => d.landscapeWidth,
  _ => d.albumWidth,
};

/// One group of results: a row of cards, or a titled list (tracks,
/// personal media, channels). [onSeeAll] when the group has more.
class SearchGroupView extends StatelessWidget {
  const SearchGroupView({
    super.key,
    required this.hits,
    required this.remember,
    this.onSeeAll,
  });

  final SearchHits hits;

  /// Wraps the opening of a result (remembers the query).
  final void Function(VoidCallback open) remember;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final title = searchSectionTitle(l, hits.section);
    if (!_isList(hits.section)) {
      return MediaRow(
        title: title,
        itemCount: hits.items.length,
        height: _rowHeight(d, hits.section, MediaQuery.textScalerOf(context)),
        onSeeAll: onSeeAll,
        seeAllTileWidth: _cardWidth(d, hits.section),
        itemBuilder: (context, i) => _card(context, hits, i, remember),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            0,
            d.pageInsets.right,
            8,
          ),
          child: Row(
            children: [
              Expanded(
                // As wide as its words: a reader outlines them, not the row.
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  heightFactor: 1,
                  child: Semantics(
                    container: true,
                    header: true,
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
              ),
              if (onSeeAll != null && !d.isTv)
                TextButton(onPressed: onSeeAll, child: Text(l.commonSeeAll)),
            ],
          ),
        ),
        FocusTraversalGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < hits.items.length; i++)
                hits.section == SearchSection.tracks
                    ? Padding(
                        padding: d.pageSides,
                        child: _tile(context, hits, i, remember),
                      )
                    : _tile(context, hits, i, remember),
              // On TV the header's «Все» is not shown: a row ends the list.
              if (onSeeAll != null && d.isTv)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    d.pageInsets.left,
                    8,
                    d.pageInsets.right,
                    0,
                  ),
                  child: KButton(
                    key: ValueKey('search-see-all-${hits.section.name}'),
                    label: l.commonSeeAll,
                    icon: Icons.chevron_right,
                    onPressed: onSeeAll,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A person of the library: the photo, the name, in how many titles.
class PersonCard extends StatelessWidget {
  const PersonCard({
    super.key,
    required this.person,
    required this.width,
    required this.onTap,
  });

  final LibraryPerson person;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final titles = context.l10n.personTitles(person.titles);
    return SizedBox(
      width: width,
      child: Column(
        children: [
          KFocusable(
            onActivate: onTap,
            focusScale: d.focusScalePoster,
            radius: 999,
            lift: true,
            semanticLabel: '${person.name}, $titles',
            builder: (context, _) => AspectRatio(
              aspectRatio: 1,
              child: ExcludeSemantics(
                child: ClipOval(
                  child: PersonPhoto(name: person.name, url: person.photoUrl),
                ),
              ),
            ),
          ),
          // The name opens the page too, as under every other card.
          ExcludeSemantics(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Column(
                children: [
                  SizedBox(height: d.isTv ? 10 : 8),
                  Text(
                    person.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.titleSmall,
                  ),
                  Text(
                    titles,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.labelSmall,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A video of a personal library in the results.
class _PersonalTile extends StatelessWidget {
  const _PersonalTile({super.key, required this.hit, required this.onTap});

  final PersonalHit hit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left - 8,
        2,
        d.pageInsets.right - 8,
        2,
      ),
      child: KFocusable(
        onActivate: onTap,
        light: false,
        radius: 12,
        semanticLabel: hit.video.title,
        builder: (context, focused) => Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              Icon(
                Icons.video_library_outlined,
                size: d.isTv ? 32 : 28,
                color: KColors.textTertiary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExcludeSemantics(
                      child: Text(
                        hit.video.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    Text(
                      context.l10n.searchPersonalIn(
                        context.l10n.placeName(hit.library.name),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// «Все» of one group: every result of the query in that group.
class SearchAllScreen extends StatefulWidget {
  const SearchAllScreen({
    super.key,
    required this.section,
    required this.query,
    required this.load,
  });

  final SearchSection section;
  final String query;
  final Future<SearchHits?> Function() load;

  @override
  State<SearchAllScreen> createState() => _SearchAllScreenState();
}

class _SearchAllScreenState extends State<SearchAllScreen> {
  late Future<SearchHits?> _hits = widget.load();
  LibraryTicks? _ticks;

  /// As on the search screen: a covered page waits with reading.
  bool _seen = true;
  bool _stale = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Channels are of the network, not of the library.
    if (widget.section == SearchSection.channels) return;
    _seen = TickerMode.valuesOf(context).enabled;
    if (_seen && _stale) _libraryChanged();
    _ticks ??= LibraryTicks(
      Services.of(context).libraryChanges(),
      _libraryChanged,
    );
  }

  void _libraryChanged() {
    _stale = !_seen;
    // Not read: the old results stay.
    if (_seen) unawaited(_again().onError<Object>((_, _) {}));
  }

  @override
  void dispose() {
    _ticks?.dispose();
    super.dispose();
  }

  /// The same results once more; the old ones stay on screen meanwhile.
  Future<void> _again() async {
    final hits = await widget.load();
    if (!mounted) return;
    // Braces: a callback that returns a future is an error of setState.
    setState(() {
      _hits = SynchronousFuture(hits);
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final title = l.searchAllTitle(
      searchSectionTitle(l, widget.section),
      widget.query,
    );
    void remember(VoidCallback open) => open();
    return TitledPage(
      key: ValueKey('search-all-${widget.section.name}'),
      title: title,
      body: FutureBuilder<SearchHits?>(
        future: _hits,
        builder: (context, snap) {
          final hits = snap.data;
          final Widget body;
          if (snap.connectionState != ConnectionState.done) {
            body = _isList(widget.section)
                ? WorkWaiting(rows: 8, label: l.searchWaiting)
                : PaWaiting(
                    label: l.searchWaiting,
                    child: Padding(
                      padding: d.pageSides,
                      child: Wrap(
                        spacing: d.gap,
                        runSpacing: 18,
                        children: [
                          for (var i = 0; i < 24; i++)
                            SizedBox(
                              width: _cardWidth(d, widget.section),
                              child: WaitingCard(
                                aspect: switch (widget.section) {
                                  SearchSection.movies ||
                                  SearchSection.shows => 2 / 3,
                                  SearchSection.episodes => 16 / 9,
                                  _ => 1,
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
          } else if (snap.hasError) {
            body = SizedBox(
              height: 300,
              child: EmptyState(
                icon: Icons.error_outline,
                title: l.searchFailed,
                action: KButton(
                  key: const ValueKey('search-all-retry'),
                  autofocus: d.isTv,
                  icon: Icons.refresh_rounded,
                  label: l.commonScreenErrorRetry,
                  onPressed: () => setState(() {
                    _hits = widget.load();
                  }),
                ),
              ),
            );
          } else if (hits == null || hits.items.isEmpty) {
            body = SizedBox(
              height: 260,
              child: EmptyState(
                icon: Icons.search_off,
                art: EmptyArt.search,
                artHeight: 96,
                title: l.searchNoResults(widget.query),
              ),
            );
          } else if (_isList(widget.section)) {
            body = SearchGroupView(hits: hits, remember: remember);
          } else {
            body = Padding(
              padding: d.pageSides,
              child: FocusTraversalGroup(
                child: Wrap(
                  spacing: d.gap,
                  runSpacing: 18,
                  children: [
                    for (var i = 0; i < hits.items.length; i++)
                      _card(context, hits, i, remember),
                  ],
                ),
              ),
            );
          }
          return ListView(
            // BUG-756: an index makes a node around all the rows; cut at the edge as
            // they scroll, it holds them still for a screen reader on Windows.
            addSemanticIndexes: false,

            clipBehavior: Clip.none,
            padding: EdgeInsets.only(top: 8, bottom: d.bottomOf(context) + 90),
            children: [body],
          );
        },
      ),
    );
  }
}

/// Recent searches under the empty field: chips, so ten of them take two
/// lines and the library stays in sight (DSN-054).
class _HistoryList extends StatefulWidget {
  const _HistoryList({
    required this.entries,
    required this.onPick,
    required this.onRemove,
    required this.onClear,
    required this.onEmpty,
  });

  final List<String> entries;
  final ValueChanged<String> onPick;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;

  /// The last entry was removed.
  final VoidCallback onEmpty;

  @override
  State<_HistoryList> createState() => _HistoryListState();
}

class _HistoryListState extends State<_HistoryList> {
  final _removeNodes = <String, FocusNode>{};

  FocusNode _nodeOf(String q) =>
      _removeNodes[q] ??= FocusNode(debugLabel: 'search-history-remove');

  @override
  void dispose() {
    for (final n in _removeNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  /// BUG-343: the focus goes to the «×» that takes the place of this one.
  /// Left alone it went up to «Очистить историю», and the next Enter
  /// removed everything.
  void _remove(String q) {
    final entries = widget.entries;
    final i = entries.indexOf(q);
    final next = i + 1 < entries.length ? i + 1 : i - 1;
    if (next < 0) {
      widget.onEmpty();
    } else {
      _nodeOf(entries[next]).requestFocus();
    }
    widget.onRemove(q);
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    final d = KDensity.of(context);
    final l = context.l10n;
    return Padding(
      padding: d.pageSides,
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              container: true,
              header: true,
              child: Text(
                l.searchHistoryTitle,
                style: Theme.of(context).textTheme.titleLarge,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            SizedBox(height: d.isTv ? 10 : 12),
            Wrap(
              spacing: d.isTv ? 12 : 8,
              runSpacing: d.isTv ? 12 : 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final q in entries)
                  _HistoryChip(
                    key: ValueKey('search-history-$q'),
                    query: q,
                    onPick: () => widget.onPick(q),
                    onRemove: () => _remove(q),
                    removeNode: _nodeOf(q),
                  ),
                TextButton(
                  // As tall as a chip: the lines stand at one distance.
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: widget.onClear,
                  child: Text(l.searchHistoryClear),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A recent search: the query (tap to search again) and its «×» on one matte
/// capsule. Both are focusable on their own (the remote reaches the «×» with
/// Right).
class _HistoryChip extends StatelessWidget {
  const _HistoryChip({
    super.key,
    required this.query,
    required this.onPick,
    required this.onRemove,
    required this.removeNode,
  });

  final String query;
  final VoidCallback onPick;
  final VoidCallback onRemove;
  final FocusNode removeNode;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    const shape = BorderRadius.all(Radius.circular(999));
    Color fg(bool focused) =>
        GlassPillSurface.foreground(focused: focused, selected: false);
    BoxDecoration fill(bool focused) => BoxDecoration(
      color: focused ? KColors.focusFill : Colors.transparent,
      borderRadius: shape,
    );
    return MatteSurface(
      borderRadius: shape,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: KFocusable(
              onActivate: onPick,
              radius: 999,
              light: false,
              focusScale: 1,
              semanticLabel: query,
              builder: (context, focused) => AnimatedContainer(
                duration: KMotion.focus,
                constraints: const BoxConstraints(minHeight: 40),
                padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 10, 8),
                decoration: fill(focused),
                child: ExcludeSemantics(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: Text(
                      query,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: fg(focused),
                        fontWeight: FontWeight.w500,
                        height: 24 / (d.type.callout),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Tooltip(
            message: l.searchHistoryRemove(query),
            excludeFromSemantics: true,
            child: KFocusable(
              onActivate: onRemove,
              focusNode: removeNode,
              radius: 999,
              light: false,
              focusScale: 1,
              semanticLabel: l.searchHistoryRemove(query),
              builder: (context, focused) => AnimatedContainer(
                duration: KMotion.focus,
                // 40 px: a comfortable target for a finger or a pointer.
                width: 40,
                height: 40,
                decoration: fill(focused),
                child: Icon(
                  Icons.close,
                  size: 16,
                  color: focused ? fg(true) : KColors.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
