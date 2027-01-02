// SPDX-License-Identifier: MPL-2.0
//
// Settings v2 (DSN-029; before: UI-016, UI-041). The top level is a short
// list of groups — Library & sources, Playback, Language & interface,
// Profile, Devices & sync, Twitch, About. Each group shows its simple
// sections first; the rare ones wait behind «Дополнительно» at the bottom of
// the group (each group remembers its own switch, ADR-0232; the old single
// «Показать расширенные настройки» opens every group). Nothing was removed: every section of the old
// long page lives in exactly one group. A desktop or a wide tablet shows the
// groups and the chosen group side by side; a phone, a TV and a narrow
// window push a group page. The search field above the groups finds every
// section, simple or rare, in any group. Every row is focusable for the TV
// remote.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;
import 'package:pa_player/pa_player.dart'
    show
        ReplayGainMode,
        SkipMode,
        SystemPip,
        WindowDisplayMatcher,
        kSkipStepsSeconds;

import '../achievements/achievements_controller.dart';
import '../achievements/achievements_ui.dart';
import '../platform/picked_playlist.dart';
import '../review/review_inbox_screen.dart';
import '../branding.dart';
import '../build_info.dart';
import '../diagnostics/diagnostics.dart';
import '../diagnostics/diagnostics_section.dart';
import '../diagnostics/health_screen.dart' show openHealthScreen;
import '../features/music/music_extras_settings.dart';
import '../features/twitch/history/history_forget.dart';
import '../features/twitch/history/history_settings_page.dart';
import '../files/storage_settings.dart';
import '../flavor.dart';
import '../platform/app_menu.dart' show DesktopOs, currentDesktopOs;
import '../platform/desktop_panel.dart';
import '../platform/form_factor.dart';
import '../integration/library.dart';
import '../integration/player.dart' show AppleEngine, FrameRateMatch;
import '../l10n/l10n.dart';
import '../plus/provider_proxy_tile.dart';
import '../profiles/profile_avatar.dart';
import '../profiles/profile_flows.dart';
import '../profiles/profile_picker.dart';
import '../profiles/profiles_screen.dart';
import '../services/app_services.dart';
import '../services/image_cache_control.dart';
import '../services/own_music_engine.dart';
import '../sources/source_address.dart' show playlistDisplay;
import '../sources/source_manager.dart' show SourceType;
import '../sources/source_text.dart' show sourcePlaceIcon;
import '../theme/kinolune_theme.dart';
import '../trailers/trailer_settings_section.dart';
import '../subtitles/opensubtitles_section.dart'
    show OnlineSubtitlesScreen, kOnlineSubtitlesWords;
import '../trakt/trakt_settings.dart';
import '../twitch/live_quiet_hours_tiles.dart';
import '../widgets/availability_status.dart';
import '../widgets/cards.dart';
import '../widgets/format.dart';
import '../widgets/focusable.dart';
import '../widgets/k_panel.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/secret_storage_text.dart';
import '../widgets/settings_page.dart';
import '../widgets/k_waiting.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/sliding_lens.dart';
import '../widgets/scan_status.dart';
import 'about_screen.dart';
import 'add_source_dialog.dart';
import 'connection_status_screen.dart';
import 'anime_db_settings.dart';
import 'appearance_settings.dart';
import 'devices_screen.dart';
import 'audio_output_settings.dart';
import 'playback_media3.dart';
import 'display_match_settings.dart';
import 'downloads_screen.dart';
import 'experimental_settings.dart';
import 'haptics_settings.dart';
import 'home_live_shelf.dart' show HomeLiveRefresh, homeLiveRefreshOptions;
import 'onboarding_screen.dart';
import 'recommendations_settings.dart';
import 'show_detail_screen.dart' show orderLabel;
import 'settings_keys_screen.dart';
import 'sources_screen.dart';
import 'subtitle_settings_screen.dart';
import 'track_settings_screen.dart';
import 'server_manage_screen.dart';
import 'title_translation_settings.dart';
import 'twitch/twitch_archive_screens.dart';
import 'twitch/twitch_play.dart' show showTwitchSignIn;
import 'twitch/twitch_widgets.dart' show TwitchAccountAvatar;
import 'hash_dataset_settings.dart';
import 'tv_mode_settings.dart';
import 'ui_sounds_settings.dart';
import '../twitch/twitch_service.dart' show TwitchService;
import '../services/settings_group.dart';
import '../sources/source_manager.dart' show classifySourceMessage;
import '../sources/source_text.dart' show sourceErrorText;
import '../widgets/named_field.dart';
import '../widgets/whole_words.dart';

export '../services/settings_group.dart' show SettingsGroup;

extension SettingsGroupText on SettingsGroup {
  IconData get icon => switch (this) {
    SettingsGroup.profile => Icons.person_outline,
    SettingsGroup.library => Icons.video_library_outlined,
    SettingsGroup.playback => Icons.play_circle_outline,
    SettingsGroup.interface => Icons.translate,
    SettingsGroup.devices => Icons.devices_other_outlined,
    SettingsGroup.twitch => Icons.live_tv_outlined,
    SettingsGroup.about => Icons.info_outline,
  };

  String title(AppLocalizations l) => switch (this) {
    SettingsGroup.profile => l.settingsGroupProfile,
    SettingsGroup.library => l.settingsGroupLibrary,
    SettingsGroup.playback => l.settingsGroupPlayback,
    SettingsGroup.interface => l.settingsGroupInterface,
    SettingsGroup.devices => l.settingsGroupDevices,
    SettingsGroup.twitch => l.settingsTwitchTitle,
    SettingsGroup.about => l.settingsGroupAbout,
  };

  String subtitle(AppLocalizations l) => switch (this) {
    SettingsGroup.profile => l.settingsGroupProfileSubtitle,
    SettingsGroup.library => l.settingsGroupLibrarySubtitle,
    SettingsGroup.playback => l.settingsGroupPlaybackSubtitle,
    SettingsGroup.interface => l.settingsGroupInterfaceSubtitle,
    SettingsGroup.devices => l.settingsGroupDevicesSubtitle,
    SettingsGroup.twitch => l.settingsGroupTwitchSubtitle,
    SettingsGroup.about => l.settingsGroupAboutSubtitle,
  };
}

/// One section: its group, what it is called and contains for the search,
/// and whether it waits behind «Дополнительно» in its group.
class _Entry {
  const _Entry(
    this.group,
    this.child, {
    required this.terms,
    this.hints = const [],
    this.words = const [],
    this.advanced = false,
    this.advancedParts = const [],
  });

  final SettingsGroup group;
  final Widget child;

  /// Rows of a simple section that wait behind «Дополнительно» (Trakt: the
  /// user's own Trakt app); the group then shows the switch too.
  final List<String> advancedParts;

  /// The section title first, then its rows as they are named on screen.
  final List<String> terms;

  /// What its rows say under their names or in their menus: they bring only
  /// those rows, after the settings named so.
  final List<String> hints;

  /// Other words it is looked for by, and rows not every device has: they
  /// bring the whole section.
  final List<String> words;
  final bool advanced;

  /// How well it answers [query]: 0 by a name, 1 by something said about
  /// it; null: not at all.
  int? rank(String query, AppLocalizations l) {
    bool any(Iterable<String> of) =>
        of.any((t) => t.toLowerCase().contains(query));
    if (any(terms) || any([group.title(l)])) return 0;
    return any(hints) || any(words) ? 1 : null;
  }

  /// The section itself is what [query] names: all of its rows are shown,
  /// not only the ones with these letters.
  bool whole(String query, AppLocalizations l) => [
    terms.first,
    group.title(l),
    ...words,
  ].any((t) => t.toLowerCase().contains(query));
}

/// The groups that have at least one section on this device.
List<SettingsGroup> _groupsOf(List<_Entry> entries) => [
  for (final g in SettingsGroup.values)
    if (entries.any((e) => e.group == g)) g,
];

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _query = TextEditingController();
  final _field = FocusNode(debugLabel: 'settings-search');

  /// Two panes: the group the page beside the list was opened at, and the
  /// one that stands at its top now (the page runs on through all of them).
  SettingsGroup? _opened;
  final _shown = ValueNotifier<SettingsGroup?>(null);

  /// The group the remote is on (TV): the other half of the screen says
  /// what is inside.
  final _aimed = ValueNotifier<SettingsGroup?>(null);

  bool _searching = false;

  /// On a TV the field goes from the end of the list to its top with the
  /// first letter, and the page goes with it.
  void _follow() {
    final searching = _query.text.trim().isNotEmpty;
    if (searching == _searching) return;
    _searching = searching;
    if (!KDensity.of(context).isTv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final field = _field.context;
      if (mounted && field != null && field.mounted) {
        unawaited(Scrollable.ensureVisible(field, alignment: .5));
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _query.addListener(_follow);
  }

  @override
  void dispose() {
    _aimed.dispose();
    _shown.dispose();
    _query.dispose();
    _field.dispose();
    super.dispose();
  }

  KeyEventResult _fieldKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && _query.text.isNotEmpty) {
      _query.clear();
      return KeyEventResult.handled;
    }
    // The single-line field would move the caret; the remote moves on.
    if (key == LogicalKeyboardKey.arrowDown) {
      _field.focusInDirection(TraversalDirection.down);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      return _field.focusInDirection(TraversalDirection.up)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final search = Padding(
      padding: EdgeInsets.only(top: d.isTv ? 2 : 0, bottom: 16),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _fieldKey,
        child: ListenableBuilder(
          listenable: _query,
          builder: (context, _) => NamedField(
            name: l.settingsSearchHint,
            controller: _query,
            child: TextField(
              autocorrect: false,
              key: const ValueKey('settings-search'),
              controller: _query,
              focusNode: _field,
              textInputAction: TextInputAction.search,
              style: Theme.of(context).textTheme.bodyLarge,
              decoration: searchDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: l.settingsSearchHint,
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        key: const ValueKey('settings-search-clear'),
                        tooltip: l.commonClear,
                        onPressed: _query.clear,
                        icon: const Icon(Icons.close),
                      ),
              ),
            ),
          ),
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, box) {
        // Two panes where there is room for both and a pointer or touch to
        // pick a group; the TV remote and a phone get one list and a page
        // per group (DSN-029).
        // The right pane gets at least as much room as a phone (DSN-029
        // review: a portrait tablet of 768 squeezed it to ~290 px).
        final rightPane =
            box.maxWidth -
            (280 + d.pageInsets.left) -
            d.gap * 2 -
            d.pageInsets.right;
        // A tablet on its side has the room too; upright its touch rows
        // would lose their answers to a line of their own (DSN-054).
        final twoPanes =
            !d.isTv &&
            !d.isCompact(context) &&
            rightPane >= (d.isPhone ? 560 : 440);
        return ListenableBuilder(
          listenable: _query,
          builder: (context, _) {
            final entries = _settingsEntries(context);
            final groups = _groupsOf(entries);
            final query = _query.text.trim().toLowerCase();
            final found = query.isEmpty
                ? null
                : _SearchResults(
                    entries: entries,
                    query: query,
                    shown: _query.text.trim(),
                  );
            if (twoPanes) {
              return _twoPanes(
                context,
                search: search,
                groups: groups,
                entries: entries,
                found: found,
              );
            }
            Widget column(Widget child) =>
                Padding(padding: d.pageSides, child: child);
            if (d.isTv) {
              return _tvPanes(
                context,
                search: search,
                groups: groups,
                entries: entries,
                found: found,
              );
            }
            // Not lazy: a few panels only, and every row stays reachable by
            // focus traversal (TV remote) and by `ensureVisible`.
            return SingleChildScrollView(
              padding: EdgeInsets.only(bottom: d.bottomOf(context) + 90),
              child: _readable(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PageTitle(l.navSettings),
                    // SUB-002: the account place, hidden until M13.
                    column(const KinolunePlusAccountSlot()),
                    column(search),
                    // First run: the main action stays on the first screen
                    // (it lives in the Library group otherwise).
                    if (query.isEmpty &&
                        Services.of(context).shownSources.isEmpty)
                      column(const _FirstSourceButton()),
                    column(
                      found ??
                          _GroupList(
                            groups: groups,
                            onOpen: (g) => _openGroup(context, g, entries),
                          ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// A list of short rows is a column in the middle of a tablet, not lines
  /// across all of it (DSN-053).
  Widget _readable(Widget child) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 700),
      child: child,
    ),
  );

  /// A TV (DSN-053): the group under the remote stands large on the left,
  /// the list on the right, so the whole screen speaks and not one corner.
  Widget _tvPanes(
    BuildContext context, {
    required Widget search,
    required List<SettingsGroup> groups,
    required List<_Entry> entries,
    required _SearchResults? found,
  }) {
    final l = context.l10n;
    return SettingsTvPanes(
      over: Text(
        l.navSettings,
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(color: KColors.textSecondary),
      ),
      left: ExcludeSemantics(
        child: ValueListenableBuilder<SettingsGroup?>(
          valueListenable: _aimed,
          builder: (context, aimed, _) {
            // What was looked for and where it is, not a group beside it.
            if (found != null) {
              return SettingsTvSign(
                icon: Icons.search,
                title: found.shown,
                lines: [found.of(l).keys.map((g) => g.title(l)).join(', ')],
              );
            }
            final group = aimed ?? groups.first;
            return SettingsTvSign(
              icon: group.icon,
              title: group.title(l),
              lines: [group.subtitle(l)],
            );
          },
        ),
      ),
      children: [
        // Looking for something is the last row, and the first one once
        // there is what was found. The key keeps the field and its focus.
        if (found != null)
          KeyedSubtree(
            key: const ValueKey('settings-tv-search'),
            child: search,
          ),
        // SUB-002: the account place, hidden until M13.
        if (found == null) const KinolunePlusAccountSlot(),
        if (found == null && Services.of(context).shownSources.isEmpty)
          const _FirstSourceButton(),
        found ??
            _GroupList(
              groups: groups,
              onAim: (g) => _aimed.value = g,
              onOpen: (g) => _openGroup(context, g, entries),
            ),
        if (found == null)
          KeyedSubtree(
            key: const ValueKey('settings-tv-search'),
            child: search,
          ),
      ],
    );
  }

  /// The groups on the left; on the right one page with all of them, one
  /// after another, opened at the chosen one (DSN-054). It can be read
  /// through without a click, the lens in the list goes along.
  Widget _twoPanes(
    BuildContext context, {
    required Widget search,
    required List<SettingsGroup> groups,
    required List<_Entry> entries,
    required Widget? found,
  }) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final bottom = d.bottomOf(context) + 90;
    final opened = groups.contains(_opened) ? _opened! : groups.first;
    // DSN-053: one calm column in the middle of a wide window. The panes
    // themselves reach its edges, so the wheel turns them from there too.
    return LayoutBuilder(
      builder: (context, box) {
        final side = math.max(0.0, (box.maxWidth - _panesWidth) / 2);
        final left = side + d.pageInsets.left;
        Widget measure(Widget child) => Padding(
          padding: EdgeInsets.only(right: side + d.pageInsets.right),
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: kSettingsMeasure),
              child: child,
            ),
          ),
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 280 + left,
              child: FocusTraversalGroup(
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(bottom: bottom),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(left: side),
                        child: PageTitle(l.navSettings),
                      ),
                      Padding(
                        padding: EdgeInsets.only(left: left),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // SUB-002: the account place, hidden until M13.
                            const KinolunePlusAccountSlot(sign: 26),
                            search,
                            ValueListenableBuilder<SettingsGroup?>(
                              valueListenable: _shown,
                              builder: (context, shown, _) => _GroupList(
                                groups: groups,
                                selected: groups.contains(shown)
                                    ? shown
                                    : opened,
                                // While results are shown no group is open.
                                none: found != null,
                                onOpen: (g) {
                                  if (_query.text.isNotEmpty) _query.clear();
                                  _shown.value = g;
                                  setState(() => _opened = g);
                                  _flow.currentState?.openAt(g);
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(width: d.gap * 2),
            Expanded(
              child: FocusTraversalGroup(
                child: found != null
                    // The results start at the top.
                    ? SingleChildScrollView(
                        key: const ValueKey('settings-content'),
                        padding: EdgeInsets.only(
                          top: d.safeTop(context),
                          bottom: bottom,
                        ),
                        child: measure(found),
                      )
                    : _GroupsFlow(
                        key: _flow,
                        groups: groups,
                        opened: opened,
                        bottom: bottom,
                        onShown: (g) => _shown.value = g,
                        builder: (context, g) => measure(
                          _GroupBody(group: g, entries: entries, header: true),
                        ),
                      ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// Both panes together, in the middle of the window.
  static const _panesWidth = 1120.0;

  final _flow = GlobalKey<_GroupsFlowState>();
}

/// A phone and a TV: a page of the group. The group with nothing but the
/// paired devices goes to them at once: a page with one row says nothing.
void _openGroup(
  BuildContext context,
  SettingsGroup group,
  List<_Entry> entries,
) {
  final inside = [
    for (final e in entries)
      if (e.group == group) e.child,
  ];
  _push(
    context,
    inside.length == 1 && inside.first is _DevicesSection
        ? const DevicesScreen()
        : SettingsGroupScreen(group: group),
  );
}

/// All groups on one page, built as they come into sight. The page is
/// anchored at the group it was opened at: the ones before it lie above, so
/// nothing has to be measured to go straight to any of them.
class _GroupsFlow extends StatefulWidget {
  const _GroupsFlow({
    super.key,
    required this.groups,
    required this.opened,
    required this.bottom,
    required this.onShown,
    required this.builder,
  });

  final List<SettingsGroup> groups;
  final SettingsGroup opened;
  final double bottom;

  /// Another group came to the top of the page while it was scrolled.
  final ValueChanged<SettingsGroup> onShown;
  final Widget Function(BuildContext context, SettingsGroup group) builder;

  @override
  State<_GroupsFlow> createState() => _GroupsFlowState();
}

class _GroupsFlowState extends State<_GroupsFlow>
    with SingleTickerProviderStateMixin {
  final _scroll = ScrollController();
  final _anchor = GlobalKey();
  final _places = {for (final g in SettingsGroup.values) g: GlobalKey()};
  late final _in = AnimationController(vsync: this, value: 1);

  /// The page shows [g] from its start.
  void openAt(SettingsGroup g) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _rest = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) => _fill());
    final motion = PaMotion.of(context);
    if (motion.reduceMotion) return;
    _in
      ..duration = motion.normal
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _in.dispose();
    super.dispose();
  }

  /// Where the page stood after it was opened: at the name of the group, or
  /// higher where nothing would follow it.
  double _rest = 0;

  /// The last groups are short: the end of the ones before them stays over
  /// them, and the page is never half empty (DSN-054).
  void _fill() {
    if (!mounted || !_scroll.hasClients) return;
    final page = context.findRenderObject();
    final last = _places[widget.groups.last]!.currentContext
        ?.findRenderObject();
    if (page is! RenderBox || last is! RenderBox || !last.hasSize) return;
    final end = last.localToGlobal(Offset(0, last.size.height), ancestor: page);
    final p = _scroll.position;
    final free = page.size.height - widget.bottom / 2 - end.dy;
    if (free <= 0) return;
    _scroll.jumpTo(math.max(p.minScrollExtent, p.pixels - free));
    _rest = p.pixels;
  }

  bool _looking = false;

  /// The boxes stand at their new places after the frame.
  bool _scrolled(ScrollNotification n) {
    if (n is! ScrollUpdateNotification || n.depth != 0 || _looking) {
      return false;
    }
    _looking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _looking = false;
      if (mounted) _look();
    });
    return false;
  }

  /// Which group is read now: the last one whose name came into the upper
  /// third of the page.
  void _look() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    // Just opened: that one, however short it is.
    if (p.pixels == 0 || (p.pixels - _rest).abs() < 1) {
      return widget.onShown(widget.opened);
    }
    // The last groups may be too short to come to the top.
    if (p.pixels > 1 && p.pixels >= p.maxScrollExtent - 1) {
      return widget.onShown(widget.groups.last);
    }
    final page = context.findRenderObject();
    if (page is! RenderBox) return;
    SettingsGroup? top;
    for (final g in widget.groups) {
      final box = _places[g]!.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) continue;
      final y = box.localToGlobal(Offset.zero, ancestor: page).dy;
      if (top == null || y < page.size.height * .3) top = g;
    }
    if (top != null) widget.onShown(top);
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final at = widget.groups.indexOf(widget.opened);
    Widget place(SettingsGroup g) => KeyedSubtree(
      key: _places[g],
      child: Padding(
        padding: EdgeInsets.only(top: d.safeTop(context)),
        child: widget.builder(context, g),
      ),
    );
    return FocusEntersInPlace(
      child: NotificationListener<ScrollNotification>(
        onNotification: _scrolled,
        child: FadeTransition(
          opacity: _in,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, .015),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(_in),
            child: CustomScrollView(
              key: const ValueKey('settings-content'),
              controller: _scroll,
              center: _anchor,
              slivers: [
                SliverList.builder(
                  itemCount: at,
                  itemBuilder: (context, i) => place(widget.groups[at - 1 - i]),
                ),
                SliverList.builder(
                  key: _anchor,
                  itemCount: widget.groups.length - at,
                  itemBuilder: (context, i) => place(widget.groups[at + i]),
                ),
                SliverPadding(padding: EdgeInsets.only(bottom: widget.bottom)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A group on its own page: phones, TV, narrow windows (DSN-029).
class SettingsGroupScreen extends StatelessWidget {
  const SettingsGroupScreen({super.key, required this.group});

  final SettingsGroup group;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsPage(
      scrollKey: const ValueKey('settings-content'),
      icon: group.icon,
      title: group.title(l),
      about: KDensity.of(context).isTv ? group.subtitle(l) : null,
      children: [
        _GroupBody(
          group: group,
          entries: _settingsEntries(context),
          header: false,
        ),
      ],
    );
  }
}

/// «Add source» above the groups while there is no source yet.
class _FirstSourceButton extends StatelessWidget {
  const _FirstSourceButton();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Align(
      alignment: Alignment.centerLeft,
      child: KButton(
        key: const ValueKey('settings-add-first-source'),
        label: context.l10n.addSourceTitle,
        icon: Icons.add,
        primary: true,
        lens: true,
        onPressed: () => showAddSourceDialog(context),
      ),
    ),
  );
}

/// The glass list of groups: an icon, the name and what is inside.
class _GroupList extends StatelessWidget {
  const _GroupList({
    required this.groups,
    required this.onOpen,
    this.selected,
    this.none = false,
    this.onAim,
  });

  /// The other pane shows something else: no lens in the list.
  final bool none;

  /// The focus came to a group (TV).
  final ValueChanged<SettingsGroup>? onAim;

  final List<SettingsGroup> groups;
  final ValueChanged<SettingsGroup> onOpen;

  /// The group shown in the other pane; null on a single pane.
  final SettingsGroup? selected;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    if (selected != null) {
      // DSN-053: beside the open group a plain list, no plate; the lens
      // under the chosen one slides to the next.
      return FocusTraversalGroup(
        child: SlidingLens(
          key: const ValueKey('settings-groups'),
          selected: none ? -1 : groups.indexOf(selected!),
          radius: d.controlRadius + 4,
          children: [
            for (final g in groups)
              _GroupTile(
                group: g,
                selected: !none && g == selected,
                onTap: () => onOpen(g),
              ),
          ],
        ),
      );
    }
    if (d.isTv) {
      // No panel: a grey box in a dark room says nothing (DSN-054).
      return FocusTraversalGroup(
        child: Column(
          key: const ValueKey('settings-groups'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final g in groups)
              _GroupTile(
                group: g,
                selected: null,
                onTap: () => onOpen(g),
                onAim: onAim == null ? null : () => onAim!(g),
              ),
          ],
        ),
      );
    }
    return FocusTraversalGroup(
      child: KPanel(
        key: const ValueKey('settings-groups'),
        borderRadius: BorderRadius.circular(d.panelRadius * .75),
        padding: const EdgeInsets.all(6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, g) in groups.indexed) ...[
              // UI-073: hairlines between the rows of a grouped list.
              if (i > 0)
                Divider(
                  height: 1,
                  thickness: .5,
                  indent: 60,
                  color: KColors.stroke,
                ),
              _GroupTile(group: g, selected: null, onTap: () => onOpen(g)),
            ],
          ],
        ),
      ),
    );
  }
}

class _GroupTile extends StatelessWidget {
  const _GroupTile({
    required this.group,
    required this.onTap,
    required this.selected,
    this.onAim,
  });

  final VoidCallback? onAim;

  final SettingsGroup group;
  final VoidCallback onTap;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final l = context.l10n;
    final badge = d.isTv ? 28.0 : 34.0;
    final answer = d.isTv ? _groupAnswer(context, group) : null;
    return Semantics(
      selected: selected,
      child: KFocusable(
        key: ValueKey('settings-group-${group.name}'),
        onActivate: onTap,
        onFocusChange: onAim == null ? null : (f) => f ? onAim!() : null,
        // A flat plaque inside the glass list: no lift and no shadow, the
        // glass would clip them (DSN-029 review).
        focusScale: 1.0,
        light: false,
        shadow: false,
        frame: !d.isTv,
        radius: d.controlRadius,
        // What is inside is said by the large sign beside the list on a TV,
        // which a screen reader skips.
        semanticLabel: d.isTv
            ? '${group.title(l)}, ${group.subtitle(l)}'
            : group.title(l),
        builder: (context, focused) {
          // TV: the focused row is the light plaque of the remote; pointer
          // and keyboard: a soft highlight; the chosen group keeps a tint.
          final plaque = focused && d.isTv;
          final ink = plaque ? KColors.focusLabel : null;
          return AnimatedContainer(
            duration: PaMotion.of(context).duration(KMotion.focus),
            margin: d.isTv ? tvRowMargin : EdgeInsets.zero,
            constraints: BoxConstraints(minHeight: d.isTv ? 52 : 0),
            padding: EdgeInsets.symmetric(
              horizontal: d.isTv ? 16 : 12,
              vertical: d.isTv ? 8 : 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(
                d.isTv ? tvRowRadius : d.controlRadius,
              ),
              color: plaque
                  ? KColors.focusFill
                  : focused
                  ? KColors.overlay(.09)
                  : settingsRowColour(context),
            ),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: selected == null ? badge : 26,
                  child: Icon(
                    group.icon,
                    size: d.isTv ? 24 : 21,
                    color: plaque
                        ? KColors.focusLabel
                        : selected == false
                        ? KColors.textPrimary.withValues(alpha: .72)
                        : KColors.textPrimary,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(
                        child: WholeWords(
                          group.title(l),
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: ink,
                          ),
                        ),
                      ),
                      // The other pane says it under its title.
                      if (selected == null && !d.isTv)
                        Text(
                          group.subtitle(l),
                          style: settingsHintStyle(context)
                              ?.copyWith(color: ink),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (answer != null)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 190),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 16),
                      child: Text(
                        answer,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: settingsAnswerStyle(context)
                            ?.copyWith(color: ink),
                      ),
                    ),
                  ),
                if (selected == null)
                  Icon(Icons.chevron_right, color: ink ?? KColors.textTertiary),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// What is set in a group now, in a word or two; null: nothing short to say.
String? _groupAnswer(BuildContext context, SettingsGroup group) {
  final services = Services.of(context);
  final l = context.l10n;
  switch (group) {
    case SettingsGroup.library:
      final n = services.shownSources.length;
      return n == 0 ? null : l.settingsSourcesCount(n);
    case SettingsGroup.interface:
      return _languageName(l, services.locale.value);
    case SettingsGroup.profile:
      final ctl = services.profileControl;
      final active = ctl.available ? ctl.active : null;
      return active == null ? null : profileName(l, active);
    case SettingsGroup.devices:
      final n = services.sync.devices().where((d) => !d.thisDevice).length;
      return n == 0 ? null : l.settingsDevicesCount(n);
    case SettingsGroup.twitch:
      return services.twitch.account == null
          ? null
          : services.twitch.accountName ?? services.twitch.account!.login;
    case SettingsGroup.about:
      return services.buildInfo.appVersion;
    case SettingsGroup.playback:
      return null;
  }
}

String _languageName(AppLocalizations l, Locale? locale) =>
    switch (locale?.languageCode) {
      null => l.settingsLanguageSystem,
      _ when locale == kPseudoLocale => l.settingsLanguagePseudo,
      'ru' => l.settingsLanguageRussian,
      'uk' => l.settingsLanguageUkrainian,
      _ => l.settingsLanguageEnglish,
    };

/// The sections of one group: the simple ones, then «Дополнительно» and,
/// when it is on, the rare ones. A group with rare sections only (none on
/// this device is simple) shows them straight away.
class _GroupBody extends StatelessWidget {
  const _GroupBody({
    required this.group,
    required this.entries,
    required this.header,
  });

  final SettingsGroup group;
  final List<_Entry> entries;

  /// Title and summary of the group on top (the right pane).
  final bool header;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final d = KDensity.of(context);
    final mine = [
      for (final (i, e) in entries.indexed)
        if (e.group == group) (i, e),
    ];
    var basic = [
      for (final x in mine)
        if (!x.$2.advanced) x,
    ];
    var rare = [
      for (final x in mine)
        if (x.$2.advanced) x,
    ];
    if (basic.isEmpty) (basic, rare) = (rare, const []);
    // What «Дополнительно» opens here: rare sections and rare rows of the
    // simple ones.
    final hidden = [
      for (final x in rare) x.$2.terms.first,
      for (final x in basic) ...x.$2.advancedParts,
    ];
    return ValueListenableBuilder<Set<SettingsGroup>>(
      valueListenable: services.advancedSettingsGroups,
      builder: (context, open, _) {
        // Each group has its own «Дополнительно» (ADR-0232); a group with
        // rare sections only shows them straight away.
        final more = hidden.isEmpty || open.contains(group);
        return SettingsPageTitle(
          key: ValueKey('settings-body-${group.name}'),
          title: group.title(l),
          child: SettingsAdvancedScope(
            open: more,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (header) ...[
                  Semantics(
                    header: true,
                    child: WholeWords(
                      group.title(l),
                      key: const ValueKey('settings-group-title'),
                      heading: true,
                      style: theme.textTheme.headlineLarge,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                for (final (i, e) in basic)
                  KeyedSubtree(key: ValueKey(i), child: e.child),
                if (hidden.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(bottom: d.isTv ? 22 : 28),
                    child: SettingsRows(
                      child: SettingsSwitchTile(
                        key: ValueKey('settings-advanced-${group.name}'),
                        icon: Icons.tune,
                        title: l.settingsGroupMore,
                        subtitle: l.settingsGroupMoreSubtitle(
                          hidden.join(', '),
                        ),
                        value: more,
                        onChanged: (v) =>
                            services.setAdvancedSettings(group, v),
                      ),
                    ),
                  ),
                if (more)
                  for (final (i, e) in rare)
                    KeyedSubtree(key: ValueKey(i), child: e.child),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Every section that matches the search, in any group and simple or rare.
class _SearchResults extends StatelessWidget {
  const _SearchResults({
    required this.entries,
    required this.query,
    required this.shown,
  });

  final List<_Entry> entries;

  /// Lower-case query.
  final String query;

  /// The query as typed, for the empty message.
  final String shown;

  /// The sections found by their groups, the best answers first: what is
  /// called so stands over what only speaks of it.
  Map<SettingsGroup, List<(int, _Entry)>> of(AppLocalizations l) {
    final found = <SettingsGroup, List<(int, _Entry)>>{};
    for (final rank in const [0, 1]) {
      for (final (i, e) in entries.indexed) {
        if (e.rank(query, l) == rank) (found[e.group] ??= []).add((i, e));
      }
    }
    return found;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final d = KDensity.of(context);
    final found = of(l);
    if (found.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 16, 0, 24),
        child: Text(
          l.settingsSearchEmpty(shown),
          key: const ValueKey('settings-search-empty'),
          style: theme.titleLarge?.copyWith(color: KColors.textSecondary),
        ),
      );
    }
    // The search finds every setting: rare rows of a section included. Each
    // result stands under the group where it is found without a search.
    return SettingsAdvancedScope(
      open: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final MapEntry(key: group, value: hits) in found.entries) ...[
            Padding(
              padding: EdgeInsets.fromLTRB(d.isTv ? 12 : 18, 4, 0, 10),
              child: Row(
                children: [
                  Icon(group.icon, size: 18, color: KColors.textSecondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      group.title(l),
                      style: theme.labelLarge?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SettingsPageTitle(
              title: group.title(l),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, e) in hits)
                    SettingsFound(
                      key: ValueKey(i),
                      query: e.whole(query, l) ? null : query,
                      child: e.child,
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Every section, each in its group (DSN-029). Search terms are the visible
/// titles of each section and its rows.
List<_Entry> _settingsEntries(BuildContext context) {
  final services = Services.of(context);
  final l = context.l10n;
  final offline = services.offline;
  final reducedSources = services.sourceManager.reduced;
  return [
    // ---------------------------------------------------------- basic
    if (services.profileControl.available)
      _Entry(
        SettingsGroup.profile,
        const _ProfilesSection(),
        terms: [
          l.profilesTitle,
          if (services.profileControl.active case final p?) profileName(l, p),
          if (services.achievements.view != AchievementsView.none)
            l.achievementsTitle,
          l.profilesSwitch,
          l.profilesManage,
          l.profilesPickerOnStart,
          if (KDensity.of(context).isTv) l.tvAskOnWake,
          l.profilesAppLock,
          l.profilesSearchLock,
        ],
        words: [l.profilesSectionSubtitle],
      ),
    _Entry(
      SettingsGroup.library,
      const _LibrarySection(),
      terms: [
        l.settingsLibrarySourcesTitle,
        l.sourcesManage,
        l.addSourceTitle,
        l.settingsScanNow,
        for (final s in services.shownSources) l.placeName(s.name),
        if (services.reviewInbox != null) l.reviewInboxTitle,
      ],
    ),
    // SRV-021: the own Kinolune server — folders, scans, status.
    if (services.serverSetup != null || services.serverFamily != null)
      _Entry(
        SettingsGroup.library,
        const ServerSettingsSection(),
        terms: [
          l.settingsServerTitle,
          for (final s in services.managedSources)
            if (s.type.ownServer) s.name,
        ],
        words: [
          l.settingsServerSubtitle,
          'Kinolune',
          l.serverManageAddFolder,
          l.serverManageRescanAll,
          l.settingsServerFamily,
          l.serverManageNoticeSwitch,
        ],
      ),
    _Entry(
      SettingsGroup.interface,
      const _LanguageSection(),
      terms: [
        l.settingsLanguageTitle,
        l.settingsInterfaceLanguage,
        l.settingsLanguagesSound,
      ],
      hints: [
        l.settingsLanguagesSoundSubtitle,
        ..._languagesSoundWords(l),
        l.settingsLanguageSystem,
        l.settingsLanguageRussian,
        l.settingsLanguageUkrainian,
        l.settingsLanguageEnglish,
      ],
    ),
    // DSN-030: «Уменьшить прозрачность» for the v2 glass.
    // TV-005: a computer as a TV; a TV box has what belongs to a TV.
    if (services.tvMode.supported || KDensity.of(context).isTv)
      _Entry(
        SettingsGroup.interface,
        const TvModeSettingsSection(),
        terms: [
          l.tvModeTitle,
          if (services.tvMode.supported) ...[
            services.tvMode.on ? l.tvModeLeave : l.tvModeOpen,
            l.tvModeOnStart,
            services.tvMode.displays == null ? l.tvOpenOnPad : l.tvOpenOnDevice,
            l.tvPadOk,
            if (services.soundsOfTvMode && services.uiSounds.backend.available)
              l.settingsUiSoundsTitle,
          ],
          l.tvModeSize,
          l.tvAmbientAfter,
          l.navHome,
          l.tvLivingStills,
          if (services.personal != null) l.tvPersonalTab,
          l.tvHints,
          if (KDensity.of(context).isTv) l.tvGlassLevel,
        ],
        hints: [
          l.tvHomeLarge,
          if (services.tvMode.supported) ...[l.tvPadOkLower, l.tvPadOkRight],
          l.tvCaptionsAfterSkip,
          l.tvHomeDense,
          if (KDensity.of(context).isTv) ...[
            l.tvGlassAuto,
            l.tvGlassFull,
            l.tvGlassQuiet,
          ],
        ],
        words: [
          l.tvModeSubtitle,
          'Big Picture',
          if (KDensity.of(context).isTv) l.settingsReduceTransparency,
        ],
      ),
    _Entry(
      SettingsGroup.interface,
      const AppearanceSettingsSection(),
      terms: [
        l.settingsAppearanceTitle,
        if (!KDensity.of(context).isTv) l.settingsReduceTransparency,
        if (hasSidebarChoice(context)) l.settingsNavSidebar,
        // UI-068.
        l.settingsDimWatched,
        l.settingsWatchedLast,
        if (DesktopPanel.present) l.settingsDesktopPanel,
        if (services.advancedSettingsGroups.value.contains(
          SettingsGroup.interface,
        ))
          l.settingsPalette,
      ],
      hints: [
        if (!KDensity.of(context).isTv) l.settingsReduceTransparencySubtitle,
        l.settingsDimWatchedSubtitle,
        l.settingsWatchedLastSubtitle,
        if (DesktopPanel.present) l.settingsDesktopPanelSubtitle,
      ],
    ),
    // UI-062: haptic feedback, phones only.
    // DSN-045: an iPad has no vibration motor.
    if (FormFactorScope.of(context) == FormFactor.phone &&
        (defaultTargetPlatform != TargetPlatform.iOS ||
            KDensity.of(context).isCompact(context)))
      _Entry(
        SettingsGroup.interface,
        const HapticsSettingsSection(),
        terms: [l.settingsHapticsTitle],
        words: [
          l.settingsHapticsSubtitle,
          l.settingsHapticsSwitch,
          l.settingsHapticsIntensity,
          if (services.filmHaptics.supported.value) ...[
            l.settingsHapticsFilm,
            l.settingsHapticsFilmSubtitle,
            l.settingsHapticsFilmLoudOnly,
          ],
        ],
      ),
    // UI-065: interface sounds where the device plays them (Android).
    // On a computer they are a part of the TV mode and stand there.
    if (services.uiSounds.supported && !services.soundsOfTvMode)
      _Entry(
        SettingsGroup.interface,
        const UiSoundsSettingsSection(),
        terms: [l.settingsUiSoundsTitle],
        words: [
          l.settingsUiSoundsSubtitle,
          l.settingsUiSoundsSwitch,
          l.settingsUiSoundsSwitchSubtitle,
        ],
      ),
    _Entry(
      SettingsGroup.devices,
      const _DevicesSection(),
      terms: [l.settingsDevicesTitle, l.devicesTitle],
      words: [l.settingsDevicesSubtitle],
    ),
    // NET-019: offline downloads.
    if (offline != null)
      _Entry(
        SettingsGroup.devices,
        ListenableBuilder(
          listenable: offline,
          builder: (context, _) =>
              OfflineSettingsSection(offline: offline, showOpen: true),
        ),
        terms: [l.offlineSettingsTitle],
        words: [
          l.offlineSettingsSubtitle,
          l.offlineSettingsFolder,
          l.offlineSettingsWifiOnly,
          l.offlineSettingsDeleteWatched,
          l.offlineSettingsOpen,
        ],
      ),
    _Entry(
      SettingsGroup.about,
      const _AboutSection(),
      terms: [
        _aboutTitle(l),
        l.settingsAboutApp(kAppName),
        l.settingsOnboarding,
        l.healthSettingsTile,
      ],
      hints: [l.healthSettingsTileSubtitle],
      words: [
        l.settingsAboutTitle,
        l.settingsAboutSubtitle(const BuildInfo().shownVersion),
      ],
    ),
    // ------------------------------------------------------- advanced
    _Entry(
      SettingsGroup.playback,
      const _PlaybackSection(),
      terms: [
        l.settingsPlaybackTitle,
        l.subtitlesStyleTitle,
        l.subtitlesOnlineTitle,
        l.settingsContinuousPlayback,
        l.settingsSkipInterval,
        l.settingsSkipSegments,
        if (services.library is LibraryTrickplay) l.settingsTrickplay,
        if (services.sync.available) l.settingsTakeoverPause,
        if (_monitorRate) l.settingsMonitorFrameRate,
        if (_displayMatch(context)) ...[
          l.settingsFrameRateMatch,
          if (services.displayMatch.value.frameRate != FrameRateMatch.off)
            l.settingsResolutionMatch,
          if (kNativeHdrPlayback) l.settingsDynamicRangeMatch,
        ],
        if (currentDesktopOs != null) l.settingsDimDisplays,
        // BUG-064: PLAY-AND-004 sound output and PLAY-AND-003 player.
        if (audioPassthroughAvailable) l.settingsAudioOutput,
        if (androidPlayerChoiceAvailable) l.settingsAndroidPlayer,
        if (_remoteAllowed(context)) l.settingsRemoteAllowed,
        if (_remotePanel(context)) l.settingsRemotePanel,
      ],
      advancedParts: [
        if (androidPlayerChoiceAvailable) l.settingsAndroidPlayer,
      ],
      hints: [
        ...kOnlineSubtitlesWords,
        if (audioPassthroughAvailable) ...[
          l.settingsAudioOutputAuto,
          l.settingsAudioOutputDecode,
          ...kAudioOutputWords,
        ],
        if (androidPlayerChoiceAvailable) ...[
          l.settingsAndroidPlayerStandard,
          l.settingsAndroidPlayerMedia3,
          ...kAndroidPlayerWords,
        ],
      ],
    ),
    _Entry(
      SettingsGroup.playback,
      const _ShowsSection(),
      advanced: true,
      terms: [
        l.settingsShowsTitle,
        l.settingsHideSpoilers,
        l.settingsEpisodeOrder,
      ],
    ),
    // UI-036: trailer autoplay and internet trailers.
    _Entry(
      SettingsGroup.playback,
      const TrailerSettingsSection(),
      advanced: true,
      terms: [
        l.settingsTrailersTitle,
        l.settingsTrailersAutoplay,
        l.settingsTrailersInternet,
      ],
    ),
    _Entry(
      SettingsGroup.playback,
      const _MusicSection(),
      advanced: true,
      terms: [
        l.settingsMusicTitle,
        l.settingsMusicGapless,
        l.settingsMusicReplayGain,
        if (AppServices.musicExclusiveAvailable) l.settingsMusicExclusive,
        if (AppServices.musicDsdToDacAvailable) l.settingsMusicDsd,
        l.eqTitle,
        l.settingsMusicLyricsOnline,
      ],
    ),
    // MUS-015: Last.fm and ListenBrainz.
    _Entry(
      SettingsGroup.playback,
      const ScrobbleSettingsSection(),
      advanced: true,
      terms: [
        l.scrobbleTitle,
        if (services.scrobbling.available) ...[
          if (services.scrobbling.offersLastfm) ...[
            'Last.fm',
            services.scrobbling.needsOwnLastfmKey
                ? l.scrobbleLastfmKey
                : l.scrobbleLastfmKeyOptional,
          ],
          'ListenBrainz',
        ],
      ],
      words: [
        if (!services.scrobbling.available) ...['Last.fm', 'ListenBrainz'],
      ],
    ),
    _Entry(
      SettingsGroup.library,
      const _MetadataSection(),
      advanced: true,
      terms: [
        l.settingsMetadataTitle,
        l.settingsMetadataLanguage,
        l.settingsKeysTitle,
        l.settingsAnimeDbTitle,
        l.settingsAnimeDbUpdates,
        l.settingsAnimeFrameSearch,
        l.settingsHashDatasetTitle,
        l.settingsTitleTranslation,
      ],
      hints: [
        l.settingsMetadataLanguageSubtitle,
        l.settingsKeysSubtitle,
        ..._keysWords(l),
      ],
      words: [l.settingsTitleModelsDelete],
    ),
    // NET-006: RSA keys of SFTP sources (RUSTSEC-2023-0071).
    if (!reducedSources)
      _Entry(
        SettingsGroup.library,
        const _NetworkSection(),
        advanced: true,
        terms: [l.settingsNetworkTitle, l.settingsSshRsaKeys],
        words: [l.settingsNetworkSubtitle, 'SFTP'],
      ),
    // UI-053: servers that are not sources and «Состояние подключений».
    _Entry(
      SettingsGroup.library,
      const ConnectionSettingsSection(),
      advanced: true,
      terms: [
        l.availabilitySettingsTitle,
        l.availabilitySettingsTile,
        for (final t in services.availability.targets)
          if (t.sourceId == null && !t.isPeer) t.name,
      ],
      hints: [l.availabilitySettingsTileSubtitle],
    ),
    // SYNC-011: Trakt sign-in, sync, the user's own Trakt app.
    if (services.trakt case final trakt?
        when AppFlavor.keylessServices || trakt.configured)
      _Entry(
        SettingsGroup.devices,
        const TraktSettingsSection(),
        advancedParts: [l.traktOwnClientTitle],
        terms: ['Trakt'],
        words: [
          l.traktSignIn,
          l.traktSyncNow,
          l.traktSignOut,
          l.traktOwnClientTitle,
          l.traktOwnClientId,
          l.traktOwnClientSecret,
          'scrobble',
        ],
      ),
    _Entry(
      SettingsGroup.twitch,
      const _TwitchSection(),
      terms: [
        l.settingsTwitchTitle,
        l.settingsShowTwitch,
        l.settingsTwitchLiveNotifications,
        if (services.liveNotifications.enabled) ...[
          l.settingsTwitchLiveQuietHours,
          if (services.liveNotifications.quietHours.on) ...[
            l.settingsTwitchLiveQuietFrom,
            l.settingsTwitchLiveQuietTo,
          ],
        ],
        l.settingsHomeLiveRefresh,
        if (_twitchArchive(services)) l.twitchArchiveSettings,
        l.twitchChatPauseAnimations,
        l.twitchHistorySettings,
        l.twitchHistoryTitle,
      ],
      words: [
        'Twitch',
        // They come with the notifications: the switch of these is shown.
        if (!services.liveNotifications.enabled) l.settingsTwitchLiveQuietHours,
        l.twitchSignIn,
        l.settingsTwitchAccountSignOut,
      ],
    ),
    // UI-035: where uploads to «Личное» go.
    if (services.filesControl != null)
      _Entry(
        SettingsGroup.library,
        const PersonalStorageSettingsSection(),
        advanced: true,
        terms: [l.filesStorageTitle],
        words: [l.filesStorageHint, l.filesStorageAuto, l.filesStorageDevice],
      ),
    // Not in store builds: the App Store takes only what is finished
    // (guideline 2.2).
    if (AppFlavor.isFull && ExperimentalSettingsSection.offered(services))
      _Entry(
        SettingsGroup.about,
        const ExperimentalSettingsSection(),
        advanced: true,
        terms: [l.settingsExperimentalTitle],
        words: [
          l.settingsExperimentalSubtitle,
          if (services.achievements.available) l.achievementsTitle,
          if (AppleEngine.available.value) l.settingsExperimentalAppleEngine,
          if (OwnMusicEngine.available) l.settingsExperimentalOwnAudio,
        ],
      ),
    _Entry(
      SettingsGroup.about,
      const _StorageSection(),
      advanced: true,
      terms: [
        l.settingsStorageTitle,
        l.settingsImageCache,
        l.settingsImageCacheLimit,
        l.settingsImageCacheClear,
      ],
      words: [l.settingsStorageSubtitle],
    ),
    // LIB-032: on-device personal picks.
    _Entry(
      SettingsGroup.profile,
      const RecommendationsSettingsSection(),
      terms: [l.settingsRecommendationsTitle, l.settingsRecommendationsSwitch],
      words: [
        l.settingsRecommendationsSubtitle,
        l.settingsRecommendationsSwitchSubtitle,
        if (services.forYou.available) ...[
          l.settingsRecommendationsHidden,
          l.settingsRecommendationsClear,
        ],
      ],
    ),
    _Entry(
      SettingsGroup.profile,
      const _PrivacySection(),
      // BUG-402: the notices about the count of installs and about passwords
      // in a file send people here.
      advanced:
          services.installCount == null && !services.secretStorage.isFallback,
      terms: [
        l.settingsPrivacyTitle,
        if (services.installCount != null) l.settingsInstallCount,
        if (services.secretStorage.known) l.settingsPrivacySecrets,
        l.settingsPrivacyClearSearch,
        l.settingsPrivacyPolicy,
      ],
    ),
    // CORE-008: opt-in logs, crash reports, the diagnostic report.
    if (Diagnostics.instance.available)
      _Entry(
        SettingsGroup.about,
        const DiagnosticsSettingsSection(),
        advanced: true,
        terms: [
          l.settingsDiagnosticsTitle,
          l.settingsDiagnosticsKeep,
          l.statusSettingsTile,
          l.settingsDiagnosticsExport,
        ],
        words: [l.settingsDiagnosticsSubtitle, l.settingsDiagnosticsClear],
      ),
  ];
}

// Which rows this device has: asked by the rows and by the search.

bool get _monitorRate =>
    currentDesktopOs == DesktopOs.windows ||
    currentDesktopOs == DesktopOs.macos ||
    currentDesktopOs == DesktopOs.linux && WindowDisplayMatcher.available;

bool _displayMatch(BuildContext context) =>
    !_monitorRate && FormFactorScope.of(context) == FormFactor.tv;

bool _remoteAllowed(BuildContext context) =>
    Services.of(context).sync.available &&
    FormFactorScope.of(context) != FormFactor.phone;

bool _remotePanel(BuildContext context) =>
    Services.of(context).sync.available &&
    FormFactorScope.of(context) == FormFactor.desktop &&
    currentDesktopOs == DesktopOs.macos;

bool _twitchArchive(AppServices services) =>
    AppFlavor.twitchArchive &&
    services.visibleArchive != null &&
    !services.profileControl.twitchHidden;

/// What is behind «Ключи и аккаунты» and «Языки и звук», for the search.
List<String> _keysWords(AppLocalizations l) => [
  l.settingsTmdbKeyLabel,
  l.settingsExtraProvidersTitle,
  l.settingsTvdbKeyLabel,
  l.settingsFanartKeyLabel,
  if (AppServices.anidbAvailable) l.settingsAnidbTitle,
  ...kOnlineSubtitlesWords,
  l.settingsAiTitle,
  'LLM',
  'Ollama',
];

List<String> _languagesSoundWords(AppLocalizations l) => [
  l.tracksAudioLanguage,
  l.tracksSubtitleLanguage,
  l.tracksDownmix,
  l.tracksNormalize,
  l.tracksLfe,
  l.tracksBoost,
];

void _push(BuildContext context, Widget screen) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

void _say(BuildContext context, String text) =>
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));

// ---------------------------------------------------------------- profiles

/// Profiles and parental control (UI-015): the active profile, switching,
/// management and the locks. Changes that weaken protection ask for the
/// parent PIN.
class _ProfilesSection extends StatelessWidget {
  const _ProfilesSection();

  Future<void> _toggle(
    BuildContext context,
    Future<void> Function() change, {
    bool needsPin = false,
  }) async {
    if (!await ensureParent(context) || !context.mounted) return;
    if (needsPin && !await ensureParentPinExists(context)) return;
    try {
      await change();
    } catch (e) {
      if (context.mounted) sayProfileError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final ctl = Services.of(context).profileControl;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final active = ctl.active;
        return SettingsSection(
          key: const ValueKey('settings-section-profiles'),
          icon: Icons.people_outline,
          title: l.profilesTitle,
          children: [
            if (active != null)
              SettingsTile(
                key: const ValueKey('settings-profile-active'),
                icon: Icons.person_outline,
                leading: ProfileAvatar.of(active, size: 40),
                title: profileName(l, active),
                subtitle: profileSummary(l, active, active: true),
                subtitleLines: 2,
                trailing: const SizedBox.shrink(),
              ),
            const AchievementsSettingsTile(),
            if (ctl.all.length > 1)
              SettingsTile(
                key: const ValueKey('settings-profiles-switch'),
                icon: Icons.switch_account_outlined,
                title: l.profilesSwitch,
                onTap: () => _push(context, const ProfilePickerScreen()),
              ),
            SettingsTile(
              key: const ValueKey('settings-profiles-manage'),
              icon: Icons.manage_accounts_outlined,
              title: l.profilesManage,
              subtitle: l.profilesManageSubtitle,
              onTap: () async {
                if (await ensureParent(context) && context.mounted) {
                  _push(context, const ProfilesScreen());
                }
              },
            ),
            SettingsSwitchTile(
              key: const ValueKey('settings-profiles-picker'),
              icon: Icons.groups_outlined,
              title: l.profilesPickerOnStart,
              subtitle: l.profilesPickerOnStartSubtitle,
              value: ctl.pickerOnStart,
              onChanged: (v) => _toggle(context, () => ctl.setPickerOnStart(v)),
            ),
            if (KDensity.of(context).isTv)
              SettingsSwitchTile(
                key: const ValueKey('settings-profiles-ask-on-wake'),
                icon: Icons.bedtime_off_outlined,
                title: l.tvAskOnWake,
                subtitle: l.profilesPickerOnStartSubtitle,
                value: ctl.asksOnWake,
                onChanged: (v) => _toggle(context, () => ctl.setAsksOnWake(v)),
              ),
            SettingsSwitchTile(
              key: const ValueKey('settings-profiles-app-lock'),
              icon: Icons.lock_outline,
              title: l.profilesAppLock,
              subtitle: l.profilesAppLockSubtitle,
              value: ctl.appLock,
              onChanged: (v) =>
                  _toggle(context, () => ctl.setAppLock(v), needsPin: v),
            ),
            SettingsSwitchTile(
              key: const ValueKey('settings-profiles-search-lock'),
              icon: Icons.screen_search_desktop_outlined,
              title: l.profilesSearchLock,
              subtitle: l.profilesSearchLockSubtitle,
              value: ctl.searchLock,
              onChanged: (v) =>
                  _toggle(context, () => ctl.setSearchLock(v), needsPin: v),
            ),
            if (ctl.restricted) SettingsNote(l.profilesRestrictedNote),
          ],
        );
      },
    );
  }
}

// ------------------------------------------------------- library & sources

/// Sources, their management and the library scan.
class _LibrarySection extends StatelessWidget {
  const _LibrarySection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-library'),
      icon: Icons.video_library_outlined,
      title: l.settingsLibrarySourcesTitle,
      rowIcons: true,
      children: [
        if (services.shownSources.isEmpty)
          SettingsNote(
            '${l.settingsNoSources}\n'
            '${l.settingsSourcesSubtitle(kAppName)}',
          ),
        for (final s in services.shownSources) _SourceTile(source: s),
        SettingsTile(
          key: const ValueKey('settings-add-source'),
          icon: Icons.add,
          title: l.addSourceTitle,
          onTap: () => showAddSourceDialog(context),
        ),
        SettingsTile(
          icon: Icons.tune,
          title: l.sourcesManage,
          subtitle: l.sourcesManageSubtitle,
          onTap: () => _push(context, const SourcesScreen()),
        ),
        const _ScanTile(),
        // META-016: recognitions to check or make.
        const ReviewInboxTile(),
      ],
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({required this.source});

  final MediaSource source;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Services.of(context).availability,
    builder: (context, _) => _tile(context),
  );

  Widget _tile(BuildContext context) {
    final services = Services.of(context);
    final managed = services.managedSource(source.id);
    final type = managed?.type;
    final l = context.l10n;
    final where = displayFilePath(
      l,
      PickedPlaylists.instance.shown(playlistDisplay(source.path)),
    );
    final about = [
      // The app's own folder, or one named by its place, says it already.
      if (where != l.devicesThisDeviceTag && where != l.placeName(source.name))
        where,
      if (source.username != null) l.settingsSourceUser(source.username!),
    ].join('  ·  ');
    final scanning =
        services.scanning && services.scanningSources.contains(source.id);
    // The scan's own row may be far below: what went wrong is said here, as
    // long as it is so (BUG-454).
    final error = switch (services.scanErrorOf(source.id)) {
      final e? when !scanning => classifySourceMessage(e),
      _ => null,
    };
    return SettingsTile(
      icon: sourcePlaceIcon(type ?? SourceType.local),
      title: l.placeName(source.name),
      subtitle: error != null
          ? sourceErrorText(l, error)
          : about.isEmpty
          ? null
          : about,
      subtitleLines: error != null ? 3 : 1,
      // What is wrong with it and what to do is said there.
      onTap: () => _push(context, const SourcesScreen()),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // UI-053: the monitor's status of the source.
          SourceAvailabilityDot(
            sourceId: source.id,
            local: type == SourceType.local,
          ),
          IconButton(
            tooltip: l.settingsScanSource,
            // During a scan of another source it waits for its turn.
            onPressed: scanning ? null : () => rescanSource(context, source.id),
            icon: scanning
                ? const KWaiting(size: 24)
                : const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: l.settingsRemoveSource,
            onPressed: managed == null
                ? null
                : () => askRemoveSource(context, managed),
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
    );
  }
}

/// «Scan now» as a row (DSN-054): when the sources were last checked by
/// themselves (LIB-024), whether recognition still runs or how much waits,
/// and the running scan as a thin line under the words.
class _ScanTile extends StatelessWidget {
  const _ScanTile();

  static String _checked(BuildContext context, RecognitionStatus s) {
    final l = context.l10n;
    final at = s.lastCheck;
    if (at == null) return l.settingsAutoCheckNotYet;
    if (s.lastCheckError case final e?) {
      return l.settingsAutoCheckFailed(
        sourceErrorText(l, classifySourceMessage(e)),
      );
    }
    final ago = DateTime.now().difference(at);
    return l.settingsAutoCheckLast(
      ago < const Duration(minutes: 1)
          ? l.settingsAutoCheckJustNow
          : ago < const Duration(hours: 1)
          ? l.settingsAutoCheckMinutesAgo(ago.inMinutes)
          : clockTimeOf(context, at),
    );
  }

  /// What recognition is doing, then what waits for it.
  static (String, String?) _recognised(
    AppLocalizations l,
    RecognitionStatus s,
  ) {
    final progress = s.progress;
    if (s.running && progress != null) {
      return (scanStatusText(l, progress), null);
    }
    final waiting = s.waiting > 0
        ? l.settingsRecognitionWaiting(s.waiting)
        : null;
    if (s.running) return (l.settingsRecognitionRunning, waiting);
    return (
      waiting ?? l.settingsRecognitionDone,
      s.worksFailed > 0 ? l.settingsRecognitionRetry(s.worksFailed) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final p = services.scanProgress;
    final scanning = services.scanning;
    // What the user started himself comes first.
    final own = p == null
        ? null
        : scanning
        ? scanStatusText(l, p)
        : p.error != null
        ? l.settingsScanFailed(
            sourceErrorText(l, classifySourceMessage(p.error!)),
          )
        : l.settingsScanUpToDate(p.filesFound);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsTile(
          key: const ValueKey('settings-scan'),
          icon: Icons.sync,
          title: scanning ? l.settingsScanning : l.settingsScanNow,
          subtitle: own ?? l.settingsLibraryAutoHint,
          subtitleLines: 3,
          onTap: scanning || services.sources.isEmpty
              ? null
              : () => services.scan(),
          trailing: scanning
              ? KWaiting(
                  progress: (p?.total ?? 0) == 0
                      ? null
                      : p!.processed / p.total!,
                )
              : const SizedBox.shrink(),
        ),
        SettingsExtra(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(50, 0, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (scanning && p?.currentPath != null)
                  Text(
                    p!.currentPath!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: settingsHintStyle(context),
                  ),
                ValueListenableBuilder<RecognitionStatus?>(
                  valueListenable: services.recognitionStatus,
                  // BUG-717: while it runs, and after it went well, what an
                  // older check by itself said is no news.
                  builder: (context, s, _) =>
                      s == null ||
                          scanning ||
                          (s.lastCheckError != null &&
                              services.scannedWellSince(s.lastCheck))
                      ? const SizedBox.shrink()
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _checked(context, s),
                              key: const ValueKey('settings-auto-check'),
                              style: settingsHintStyle(context),
                            ),
                            Text(
                              _recognised(l, s).$1,
                              key: const ValueKey(
                                'settings-recognition-status',
                              ),
                              style: settingsHintStyle(context),
                            ),
                            if (_recognised(l, s).$2 case final more?)
                              Text(more, style: settingsHintStyle(context)),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- playback

/// Subtitle style (PLAY-007), languages and sound (PLAY-004), continuous
/// playback and the takeover pause (SYNC-003).
class _PlaybackSection extends StatelessWidget {
  const _PlaybackSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-playback'),
      icon: Icons.play_circle_outline,
      title: l.settingsPlaybackTitle,
      children: [
        ValueListenableBuilder(
          valueListenable: services.subtitleSettings,
          builder: (context, settings, _) => SettingsTile(
            icon: Icons.subtitles_outlined,
            title: l.subtitlesStyleTitle,
            value: settings.useSystemStyle
                ? l.subtitlesSummarySystem
                : l.subtitlesSummaryCustom,
            onTap: () => _push(context, const SubtitleSettingsScreen()),
          ),
        ),
        // PLAY-008: «Найти субтитры» in the player.
        SettingsTile(
          key: const ValueKey('settings-online-subtitles'),
          icon: Icons.travel_explore_outlined,
          title: l.subtitlesOnlineTitle,
          also: kOnlineSubtitlesWords,
          onTap: () => _push(context, const OnlineSubtitlesScreen()),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: services.continuousPlayback,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-continuous-playback'),
            icon: Icons.playlist_play,
            title: l.settingsContinuousPlayback,
            subtitle: l.settingsContinuousPlaybackSubtitle,
            value: on,
            onChanged: services.setContinuousPlayback,
          ),
        ),
        // PLAY-AND-005: frame rate and resolution of the TV.
        // PLAY-DSK-008, PLAY-APL-009: the monitor of a computer; on Linux
        // where the desktop lets it be changed.
        if (_monitorRate)
          monitorFrameRateTile(context)
        else if (_displayMatch(context))
          ...displayMatchTiles(context),
        // PLAY-AND-004: passthrough over HDMI or always PCM (Android).
        ...audioOutputTiles(context),
        // PLAY-AND-003: Media3 (beta) in place of the standard player.
        ...androidPlayerTiles(context),
        if (currentDesktopOs != null)
          ValueListenableBuilder<bool>(
            valueListenable: SystemPip.instance.dimOthers,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-dim-displays'),
              icon: Icons.desktop_windows_outlined,
              title: l.settingsDimDisplays,
              subtitle: l.settingsDimDisplaysSubtitle,
              value: on,
              onChanged: services.setDimOtherDisplays,
            ),
          ),
        ValueListenableBuilder<int>(
          valueListenable: services.skipSeconds,
          builder: (context, seconds, _) => SettingsChoiceTile<int>(
            key: const ValueKey('settings-skip-interval'),
            icon: Icons.forward_10,
            title: l.settingsSkipInterval,
            hint: l.settingsSkipIntervalSubtitle,
            value: seconds,
            options: kSkipStepsSeconds,
            label: l.settingsSkipSeconds,
            onChanged: services.setSkipSeconds,
          ),
        ),
        ValueListenableBuilder<SkipMode>(
          valueListenable: services.skipMode,
          builder: (context, mode, _) => SettingsChoiceTile<SkipMode>(
            key: const ValueKey('settings-skip-mode'),
            icon: Icons.fast_forward_outlined,
            title: l.settingsSkipSegments,
            hint: l.settingsSkipSegmentsHint,
            value: mode,
            options: const [
              SkipMode.button,
              SkipMode.auto,
              SkipMode.instant,
              SkipMode.off,
            ],
            label: (m) => switch (m) {
              SkipMode.button => l.settingsSkipModeButton,
              SkipMode.auto => l.settingsSkipModeAuto,
              SkipMode.instant => l.settingsSkipModeInstant,
              SkipMode.off => l.settingsSkipModeOff,
            },
            onChanged: services.setSkipMode,
          ),
        ),
        // PLAY-018: the menus of Blu-ray discs.
        if (services.library is LibraryDiscMenu)
          ValueListenableBuilder<bool>(
            valueListenable: services.discMenus,
            builder: (context, on, _) => SettingsChoiceTile<bool>(
              key: const ValueKey('settings-disc-menus'),
              icon: Icons.album_outlined,
              title: l.discMenuTitle,
              hint: l.settingsDiscMenuHint,
              value: on,
              options: const [true, false],
              label: (show) =>
                  show ? l.settingsDiscMenuShow : l.settingsDiscMenuSkip,
              onChanged: services.setDiscMenus,
            ),
          ),
        if (services.library is LibraryTrickplay)
          ValueListenableBuilder<bool>(
            valueListenable: services.trickplayGenerate,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-trickplay'),
              icon: Icons.burst_mode_outlined,
              title: l.settingsTrickplay,
              subtitle: l.settingsTrickplaySubtitle,
              value: on,
              onChanged: services.setTrickplayGenerate,
            ),
          ),
        if (services.sync.available)
          ValueListenableBuilder<bool>(
            valueListenable: services.handoff.pauseOnTakeover,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-takeover-pause'),
              icon: Icons.pause_circle_outline,
              title: l.settingsTakeoverPause,
              subtitle: l.settingsTakeoverPauseSubtitle,
              value: on,
              onChanged: services.setPauseOnTakeover,
            ),
          ),
        // UI-050: a phone is the one that controls.
        if (_remoteAllowed(context))
          ValueListenableBuilder<bool>(
            valueListenable: services.remoteAllowed,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-remote-allowed'),
              icon: Icons.settings_remote_outlined,
              title: l.settingsRemoteAllowed,
              subtitle: l.settingsRemoteAllowedSubtitle,
              value: on,
              onChanged: services.setRemoteAllowed,
            ),
          ),
        // UI-051: the notch or the menu bar of a Mac.
        if (_remotePanel(context))
          ValueListenableBuilder<bool>(
            valueListenable: services.remotePanel,
            builder: (context, on, _) => SettingsSwitchTile(
              key: const ValueKey('settings-remote-panel'),
              icon: Icons.picture_in_picture_alt_outlined,
              title: l.settingsRemotePanel,
              subtitle: l.settingsRemotePanelSubtitle,
              value: on,
              onChanged: services.setRemotePanel,
            ),
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------- shows

/// Hide Spoilers and the default episode order (UI-010).
class _ShowsSection extends StatelessWidget {
  const _ShowsSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-shows'),
      icon: Icons.tv_outlined,
      title: l.settingsShowsTitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.hideSpoilers,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-hide-spoilers'),
            icon: Icons.visibility_off_outlined,
            title: l.settingsHideSpoilers,
            subtitle: l.settingsHideSpoilersSubtitle,
            value: on,
            onChanged: services.setHideSpoilers,
          ),
        ),
        ValueListenableBuilder<EpisodeOrder>(
          valueListenable: services.defaultEpisodeOrder,
          builder: (context, order, _) => SettingsChoiceTile<EpisodeOrder>(
            key: const ValueKey('settings-episode-order'),
            icon: Icons.format_list_numbered,
            title: l.settingsEpisodeOrder,
            hint: l.settingsEpisodeOrderSubtitle,
            value: order,
            options: EpisodeOrder.values,
            label: (o) => orderLabel(l, o),
            onChanged: services.setDefaultEpisodeOrder,
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------- music

/// Gapless playback and ReplayGain (MUS-002), the equalizer (MUS-015),
/// online lyrics lookup (MUS-006).
class _MusicSection extends StatelessWidget {
  const _MusicSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final profile = services.music.audioProfile;
    return SettingsSection(
      key: const ValueKey('settings-section-music'),
      icon: Icons.music_note_outlined,
      title: l.settingsMusicTitle,
      children: [
        SettingsSwitchTile(
          key: const ValueKey('settings-music-gapless'),
          icon: Icons.album_outlined,
          title: l.settingsMusicGapless,
          subtitle: l.settingsMusicGaplessSubtitle,
          value: profile.gapless,
          onChanged: (v) => services.setMusicAudio(gapless: v),
        ),
        SettingsChoiceTile<ReplayGainMode>(
          key: const ValueKey('settings-replay-gain'),
          icon: Icons.equalizer,
          title: l.settingsMusicReplayGain,
          value: profile.replayGain,
          options: const [
            ReplayGainMode.auto,
            ReplayGainMode.track,
            ReplayGainMode.album,
            ReplayGainMode.off,
          ],
          label: (m) => switch (m) {
            ReplayGainMode.auto => l.settingsReplayGainAuto,
            ReplayGainMode.track => l.settingsReplayGainTrack,
            ReplayGainMode.album => l.settingsReplayGainAlbum,
            ReplayGainMode.off => l.settingsReplayGainOff,
          },
          onChanged: (m) => services.setMusicAudio(replayGain: m),
        ),
        if (AppServices.musicExclusiveAvailable)
          SettingsSwitchTile(
            key: const ValueKey('settings-music-exclusive'),
            icon: Icons.high_quality_outlined,
            title: l.settingsMusicExclusive,
            subtitle: defaultTargetPlatform == TargetPlatform.android
                ? l.settingsMusicExclusiveUsbSubtitle
                : l.settingsMusicExclusiveSubtitle,
            value: profile.exclusive,
            onChanged: (v) => services.setMusicAudio(exclusive: v),
          ),
        if (AppServices.musicDsdToDacAvailable && profile.exclusive)
          SettingsSwitchTile(
            key: const ValueKey('settings-music-dsd'),
            icon: Icons.graphic_eq,
            title: l.settingsMusicDsd,
            subtitle: l.settingsMusicDsdSubtitle,
            value: profile.dsdToDac,
            onChanged: (v) => services.setMusicAudio(dsdToDac: v),
          ),
        // MUS-015: the 10-band equalizer of the profile.
        const EqualizerTile(),
        // MUS-006: LRCLIB for lyrics the files do not have (privacy).
        ValueListenableBuilder<bool>(
          valueListenable: services.lyricsOnline,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-music-lyrics-online'),
            icon: Icons.lyrics_outlined,
            title: l.settingsMusicLyricsOnline,
            subtitle: l.settingsMusicLyricsOnlineSubtitle,
            value: on,
            onChanged: services.setLyricsOnline,
          ),
        ),
      ],
    );
  }
}

// ----------------------------------------------------------------- devices

/// Pairing and LAN sync (UI-019).
class _DevicesSection extends StatelessWidget {
  const _DevicesSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-devices'),
      icon: Icons.devices_other,
      title: l.settingsDevicesTitle,
      children: [
        // UI-053: sync through a channel that is down waits.
        const SyncPausedPlate(),
        SettingsTile(
          icon: Icons.devices,
          title: l.devicesTitle,
          value: l.settingsDevicesCount(
            services.sync.devices().where((d) => !d.thisDevice).length,
          ),
          onTap: () => _push(context, const DevicesScreen()),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- metadata

/// The language of descriptions, the anime database, titles for the search,
/// and the way to the user's own keys.
class _MetadataSection extends StatelessWidget {
  const _MetadataSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    String languageName(String? tag) => switch (tag) {
      null => l.settingsMetadataLanguageUi,
      'ru-RU' => l.settingsLanguageRussian,
      'uk-UA' => l.settingsLanguageUkrainian,
      _ => l.settingsLanguageEnglish,
    };
    return SettingsSection(
      key: const ValueKey('settings-section-metadata'),
      icon: Icons.auto_awesome_outlined,
      title: l.settingsMetadataTitle,
      children: [
        ValueListenableBuilder<String?>(
          valueListenable: services.metadataLanguage,
          builder: (context, tag, _) => SettingsChoiceTile<String?>(
            key: const ValueKey('settings-metadata-language'),
            icon: Icons.translate,
            title: l.settingsMetadataLanguage,
            hint: l.settingsMetadataLanguageSubtitle,
            value: tag,
            options: const [null, ...AppServices.metadataLanguages],
            label: languageName,
            onChanged: services.setMetadataLanguage,
          ),
        ),
        // SUB-014: posters and subtitles without keys, for Kinolune+.
        const ProviderProxyTile(),
        // DSN-054: TMDB, TheTVDB, Fanart.tv, AniDB, OpenSubtitles, the AI.
        SettingsTile(
          key: const ValueKey('settings-keys-open'),
          icon: Icons.key_outlined,
          title: l.settingsKeysTitle,
          subtitle: l.settingsKeysSubtitle,
          subtitleLines: 2,
          also: _keysWords(l),
          onTap: () => _push(context, const SettingsKeysScreen()),
        ),
        // META-030: the anime database and its daily update.
        const AnimeDbSettings(),
        // META-022: the open dataset of file hashes.
        const HashDatasetSettings(),
        // META-041: titles translated on the device for the search.
        const TitleTranslationSettings(),
      ],
    );
  }
}

// ---------------------------------------------------------------- language

/// Interface language: the system locale by default, or a manual choice that
/// is kept in Preferences (UI-020).
class _LanguageSection extends StatelessWidget {
  const _LanguageSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return ValueListenableBuilder<Locale?>(
      valueListenable: services.locale,
      builder: (context, current, _) {
        return SettingsSection(
          key: const ValueKey('settings-section-language'),
          icon: Icons.language,
          title: l.settingsLanguageTitle,
          children: [
            SettingsChoiceTile<Locale?>(
              key: const ValueKey('settings-language'),
              icon: Icons.language,
              title: l.settingsInterfaceLanguage,
              value: current,
              options: [
                null,
                const Locale('en'),
                const Locale('ru'),
                const Locale('uk'),
                if (kDebugMode || current == kPseudoLocale) kPseudoLocale,
              ],
              label: (locale) => _languageName(l, locale),
              onChanged: services.setLocale,
            ),
            // PLAY-004: audio and subtitle languages and the sound
            // processing of the profile (UI-041: basic, next to the
            // interface language).
            SettingsTile(
              key: const ValueKey('settings-languages-sound'),
              icon: Icons.translate,
              title: l.settingsLanguagesSound,
              subtitle: l.settingsLanguagesSoundSubtitle,
              subtitleLines: 2,
              also: _languagesSoundWords(l),
              onTap: () => _push(context, const TrackSettingsScreen()),
            ),
          ],
        );
      },
    );
  }
}

// ----------------------------------------------------------------- network

/// How the app connects to network sources (UI-041, advanced): the RSA keys
/// of SFTP sources (NET-006, RUSTSEC-2023-0071).
class _NetworkSection extends StatelessWidget {
  const _NetworkSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-network'),
      icon: Icons.lan_outlined,
      title: l.settingsNetworkTitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.sshRsaKeys,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-ssh-rsa-keys'),
            icon: Icons.key_outlined,
            title: l.settingsSshRsaKeys,
            subtitle: l.settingsSshRsaKeysSubtitle,
            subtitleLines: wholeSubtitle,
            value: on,
            onChanged: services.setSshRsaKeys,
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ twitch

/// Twitch: the navigation toggle (UI-002) and the chat's "pause animated
/// emotes" (TWI-012).
class _TwitchSection extends StatelessWidget {
  const _TwitchSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.showTwitch, services.twitch]),
      builder: (context, _) => _section(
        context,
        services,
        // Switched off and signed out, the rest changes nothing; the search
        // finds it all the same.
        used:
            services.showTwitch.value ||
            services.twitch.account != null ||
            SettingsFound.of(context) != null,
      ),
    );
  }

  Widget _section(
    BuildContext context,
    AppServices services, {
    required bool used,
  }) {
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-twitch'),
      icon: Icons.live_tv_outlined,
      title: l.settingsTwitchTitle,
      children: [
        // TWI-032: the account with its Twitch name and avatar.
        const _TwitchAccountCard(),
        ValueListenableBuilder<bool>(
          valueListenable: services.showTwitch,
          builder: (context, show, _) => SettingsSwitchTile(
            key: const ValueKey('settings-show-twitch'),
            icon: Icons.view_sidebar_outlined,
            title: l.settingsShowTwitch,
            subtitle: l.settingsShowTwitchSubtitle,
            value: show,
            onChanged: services.setShowTwitch,
          ),
        ),
        if (used) ...[
          // TWI-046: how often «Сейчас в эфире» on Home asks Twitch.
          ValueListenableBuilder<Duration>(
            valueListenable: HomeLiveRefresh.of(services.preferences),
            builder: (context, period, _) => SettingsChoiceTile<Duration>(
              key: const ValueKey('settings-home-live-refresh'),
              icon: Icons.update_rounded,
              title: l.settingsHomeLiveRefresh,
              hint: l.settingsHomeLiveRefreshHint,
              value: period,
              options: homeLiveRefreshOptions,
              label: (d) => switch (d.inSeconds) {
                < 60 => l.settingsHomeLiveEverySeconds(d.inSeconds),
                60 => l.settingsHomeLiveEveryMinute,
                _ => l.settingsHomeLiveEveryMinutes(d.inMinutes),
              },
              onChanged: HomeLiveRefresh.of(services.preferences).set,
            ),
          ),
          // TWI-009: "X is live" for favourites, with what the platform can
          // honestly promise.
          ListenableBuilder(
            listenable: services.liveNotifications,
            builder: (context, _) {
              final live = services.liveNotifications;
              final signedIn = services.twitch.account != null || live.running;
              return SettingsSwitchTile(
                key: const ValueKey('settings-twitch-live-notifications'),
                icon: Icons.notifications_active_outlined,
                title: l.settingsTwitchLiveNotifications,
                subtitle: !signedIn
                    ? l.settingsTwitchLiveSignIn
                    : switch (defaultTargetPlatform) {
                        TargetPlatform.android => l.settingsTwitchLiveAndroid,
                        TargetPlatform.iOS => l.settingsTwitchLiveIos,
                        _ => l.settingsTwitchLiveDesktop,
                      },
                subtitleLines: wholeSubtitle,
                value: live.enabled,
                onChanged: live.setEnabled,
              );
            },
          ),
          // TWI-050: quiet hours, while live notifications are on.
          LiveQuietHoursTiles(live: services.liveNotifications),
        ],
        // TWI-019: folders, quotas, file names and import of downloads and
        // recordings (full builds; never for a profile without Streams).
        if (_twitchArchive(services))
          SettingsTile(
            key: const ValueKey('settings-twitch-archive'),
            icon: Icons.video_library_outlined,
            title: l.twitchArchiveSettings,
            subtitle: l.twitchArchiveStorageSubtitle,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const TwitchArchiveSettingsScreen(),
              ),
            ),
          ),
        if (used)
          ValueListenableBuilder<bool>(
            valueListenable: services.twitchChatPauseAnimations,
            builder: (context, pause, _) => SettingsSwitchTile(
              key: const ValueKey('settings-twitch-chat-pause-animations'),
              icon: Icons.motion_photos_paused_outlined,
              title: l.twitchChatPauseAnimations,
              subtitle: l.settingsTwitchChatPauseAnimationsSubtitle,
              value: pause,
              onChanged: services.setTwitchChatPauseAnimations,
            ),
          ),
        // TWI-053: what is kept of the chats, its size, deleting it.
        if (services.visibleHistory != null)
          SettingsTile(
            key: const ValueKey('settings-twitch-history'),
            icon: Icons.forum_outlined,
            title: l.twitchHistorySettings,
            subtitle: l.twitchHistorySettingsHint,
            onTap: () => openTwitchHistorySettings(context),
          ),
      ],
    );
  }
}

/// Settings → Twitch → account (TWI-032): avatar, name and login with
/// "Update" and "Sign out", or "Sign in" when signed out.
class _TwitchAccountCard extends StatelessWidget {
  const _TwitchAccountCard();

  @override
  Widget build(BuildContext context) {
    final twitch = Services.of(context).twitch;
    return ListenableBuilder(
      listenable: twitch,
      builder: (context, _) => _card(context, twitch),
    );
  }

  Widget _card(BuildContext context, TwitchService twitch) {
    final l = context.l10n;
    final account = twitch.account;
    if (account == null && !twitch.canSignIn) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final name = twitch.accountName;
    if (!SettingsFound.shows(context, [name, account?.login])) {
      return const SizedBox.shrink();
    }
    final buttons = [
      if (account != null) ...[
        IconButton(
          key: const ValueKey('settings-twitch-account-refresh'),
          tooltip: l.twitchAccountRefresh,
          icon: const Icon(Icons.refresh_rounded),
          onPressed: () => twitch.refreshAccount(force: true),
        ),
        KButton(
          key: const ValueKey('settings-twitch-sign-out'),
          label: l.settingsTwitchAccountSignOut,
          onPressed: () => unawaited(signOutOfTwitch(context)),
        ),
      ] else
        KButton(
          key: const ValueKey('settings-twitch-sign-in'),
          label: l.twitchSignIn,
          onPressed: () => showTwitchSignIn(context),
        ),
    ];
    final who = Row(
      children: [
        if (account != null)
          TwitchAccountAvatar(
            login: account.login,
            name: name ?? account.login,
            url: twitch.accountProfile?.avatarUrl,
            size: 40,
          )
        else
          const Icon(Icons.account_circle_outlined, size: 40),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                account == null
                    ? l.settingsTwitchAccountSignedOut
                    : name ?? account.login,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium,
              ),
              Text(
                account == null
                    ? l.settingsTwitchAccountSignedOutHint
                    : l.twitchSignedInAs(account.login),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: settingsHintStyle(context),
              ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      key: const ValueKey('settings-twitch-account'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: LayoutBuilder(
        builder: (context, box) {
          // BUG-423: large letters on a phone leave no room for the name
          // beside the buttons, and at last none for the buttons.
          final large = MediaQuery.textScalerOf(context).scale(1) * 300;
          if (box.maxWidth < large) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                who,
                const SizedBox(height: 10),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  runSpacing: 8,
                  children: buttons,
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: who),
              for (final (i, b) in buttons.indexed) ...[
                if (i > 0) const SizedBox(width: 4),
                b,
              ],
            ],
          );
        },
      ),
    );
  }
}

// ----------------------------------------------------------------- storage

/// `256 MB`, `1.5 GB`: binary units, as the cache limits are.
String formatCacheSize(AppLocalizations l, Locale locale, int bytes) {
  final tag = locale.toLanguageTag();
  const gib = 1 << 30;
  if (bytes >= gib) {
    return l.detailSizeGb(NumberFormat('0.#', tag).format(bytes / gib));
  }
  return l.detailSizeMb(NumberFormat('0', tag).format(bytes / (1 << 20)));
}

/// The image cache (LIB-013): usage, limit, clearing.
class _StorageSection extends StatelessWidget {
  const _StorageSection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    final cache = services.imageCache;
    ImageCacheUsage? usage;
    try {
      usage = cache?.usage();
    } catch (e) {
      debugPrint('Image cache usage not read: $e');
    }
    String size(int b) => formatCacheSize(l, locale, b);
    final limits = {...imageCacheLimits, ?usage?.maxBytes}.toList()..sort();
    return SettingsSection(
      key: const ValueKey('settings-section-storage'),
      icon: Icons.storage_outlined,
      title: l.settingsStorageTitle,
      subtitle: l.settingsStorageSubtitle,
      children: [
        if (cache == null || usage == null)
          SettingsTile(
            icon: Icons.image_outlined,
            title: l.settingsImageCache,
            subtitle: l.settingsImageCacheUnavailable,
            subtitleLines: 2,
          )
        else ...[
          SettingsTile(
            key: const ValueKey('settings-image-cache-usage'),
            icon: Icons.image_outlined,
            title: l.settingsImageCache,
            subtitle: l.settingsImageCacheUsage(
              usage.files,
              size(usage.bytes),
              size(usage.maxBytes),
            ),
          ),
          SettingsChoiceTile<int>(
            key: const ValueKey('settings-image-cache-limit'),
            icon: Icons.data_usage,
            title: l.settingsImageCacheLimit,
            value: usage.maxBytes,
            options: limits,
            label: size,
            onChanged: services.setImageCacheLimit,
          ),
          SettingsTile(
            key: const ValueKey('settings-image-cache-clear'),
            icon: Icons.delete_sweep_outlined,
            title: l.settingsImageCacheClear,
            onTap: () async {
              await services.clearImageCache();
              if (context.mounted) _say(context, l.settingsImageCacheCleared);
            },
            trailing: const SizedBox.shrink(),
          ),
        ],
      ],
    );
  }
}

// ----------------------------------------------------------------- privacy

class _PrivacySection extends StatelessWidget {
  const _PrivacySection();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final installCount = services.installCount;
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-privacy'),
      icon: Icons.shield_outlined,
      title: l.settingsPrivacyTitle,
      children: [
        SettingsNote(
          installCount == null
              ? l.settingsPrivacyBody(kAppName)
              : l.settingsPrivacyBodyCounted(kAppName),
        ),
        // SUB-030: the anonymous count, only in builds with our backend.
        if (installCount != null)
          ListenableBuilder(
            listenable: installCount,
            builder: (context, _) => SettingsSwitchTile(
              key: const ValueKey('settings-install-count'),
              icon: Icons.bar_chart_rounded,
              title: l.settingsInstallCount,
              subtitle: l.settingsInstallCountSubtitle,
              value: installCount.on,
              onChanged: (v) => unawaited(installCount.setOn(v)),
            ),
          ),
        // CORE-007: OS keychain or the encrypted fallback file.
        if (services.secretStorage.known)
          SettingsTile(
            key: const ValueKey('settings-secret-storage'),
            icon: services.secretStorage.isFallback
                ? Icons.lock_open_outlined
                : Icons.lock_outline,
            title: l.settingsPrivacySecrets,
            subtitle: secretStorageText(l, services.secretStorage),
            subtitleLines: 8,
            trailing: const SizedBox.shrink(),
          ),
        SettingsTile(
          key: const ValueKey('settings-clear-search'),
          icon: Icons.manage_search,
          title: l.settingsPrivacyClearSearch,
          onTap: () async {
            await services.clearSearchHistory();
            if (context.mounted) _say(context, l.settingsPrivacySearchCleared);
          },
          trailing: const SizedBox.shrink(),
        ),
        SettingsLinkTile(
          icon: Icons.policy_outlined,
          title: l.settingsPrivacyPolicy,
          url: privacyPolicyUrl(context.l10n.localeName).toString(),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------- about

/// A store updates its builds by itself: no word of updates there.
String _aboutTitle(AppLocalizations l) =>
    AppFlavor.isFull ? l.settingsUpdatesAboutTitle : l.settingsAboutTitle;

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-about'),
      icon: Icons.info_outline,
      title: _aboutTitle(l),
      children: [
        // UI-044: «Всё ли в порядке» — basic, so everybody finds it.
        SettingsTile(
          key: const ValueKey('settings-health'),
          icon: Icons.health_and_safety_outlined,
          title: l.healthSettingsTile,
          subtitle: l.healthSettingsTileSubtitle,
          onTap: () => openHealthScreen(context),
        ),
        SettingsTile(
          icon: Icons.info_outline,
          title: l.settingsAboutApp(kAppName),
          value: Services.of(context).buildInfo.shownVersion,
          onTap: () => _push(context, const AboutScreen()),
        ),
        // UI-004: the first-run setup, again.
        SettingsTile(
          key: const ValueKey('settings-onboarding'),
          icon: Icons.assistant_outlined,
          title: l.settingsOnboarding,
          onTap: () => openOnboarding(context),
        ),
      ],
    );
  }
}
