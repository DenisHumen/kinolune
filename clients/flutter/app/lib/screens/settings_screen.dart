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
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMotion, PaSpectralEdge;
import 'package:pa_player/pa_player.dart'
    show
        ReplayGainMode,
        SkipMode,
        SystemPip,
        WindowDisplayMatcher,
        kSkipStepsSeconds;

import '../achievements/achievements_controller.dart';
import '../achievements/achievements_ui.dart';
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
import '../platform/form_factor.dart';
import '../integration/library.dart';
import '../integration/player.dart' show AppleEngine;
import '../l10n/l10n.dart';
import '../plus/provider_proxy_tile.dart';
import '../profiles/profile_avatar.dart';
import '../profiles/profile_flows.dart';
import '../profiles/profile_picker.dart';
import '../profiles/profiles_screen.dart';
import '../services/app_services.dart';
import '../services/image_cache_control.dart';
import '../services/own_music_engine.dart';
import '../services/secure_store.dart';
import '../sources/source_address.dart' show playlistDisplay;
import '../theme/kinolune_theme.dart';
import '../trailers/trailer_settings_section.dart';
import '../trakt/trakt_settings.dart';
import '../twitch/live_quiet_hours_tiles.dart';
import '../widgets/availability_status.dart';
import '../widgets/cards.dart';
import '../widgets/format.dart';
import '../widgets/focusable.dart';
import '../widgets/k_panel.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/secret_storage_text.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/sliding_lens.dart';
import '../widgets/scan_status.dart';
import 'about_screen.dart';
import 'add_source_dialog.dart';
import 'connection_status_screen.dart';
import 'ai_fallback_settings.dart';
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
import '../widgets/k_overlays.dart';
import '../widgets/named_field.dart';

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
    this.advanced = false,
    this.advancedParts = const [],
  });

  final SettingsGroup group;
  final Widget child;

  /// Rows of a simple section that wait behind «Дополнительно» (Trakt: the
  /// user's own Trakt app); the group then shows the switch too.
  final List<String> advancedParts;

  /// The section title first, then its rows.
  final List<String> terms;
  final bool advanced;

  bool matches(String query, AppLocalizations l) =>
      terms.any((t) => t.toLowerCase().contains(query)) ||
      group.title(l).toLowerCase().contains(query);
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

  /// The group shown next to the list (two panes); the first one at start.
  SettingsGroup? _selected;

  /// The group the remote is on (TV): the other half of the screen says
  /// what is inside.
  final _aimed = ValueNotifier<SettingsGroup?>(null);

  @override
  void dispose() {
    _aimed.dispose();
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
    final entries = _settingsEntries(context);
    final groups = _groupsOf(entries);

    final search = Padding(
      padding: const EdgeInsets.only(bottom: 16),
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
        final twoPanes = !d.isTv && !d.isPhone && rightPane >= 440;
        return ListenableBuilder(
          listenable: _query,
          builder: (context, _) {
            final query = _query.text.trim().toLowerCase();
            final found = query.isEmpty
                ? null
                : _SearchResults(
                    entries: entries,
                    query: query,
                    shown: _query.text.trim(),
                  );
            if (twoPanes) {
              final selected = groups.contains(_selected)
                  ? _selected!
                  : groups.first;
              return _twoPanes(
                context,
                search: search,
                groups: groups,
                selected: selected,
                content:
                    found ??
                    _GroupBody(group: selected, entries: entries, header: true),
              );
            }
            Widget column(Widget child) =>
                Padding(padding: d.pageSides, child: child);
            if (d.isTv) {
              return _tvPanes(
                context,
                search: search,
                groups: groups,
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
                    if (query.isEmpty && Services.of(context).sources.isEmpty)
                      column(const _FirstSourceButton()),
                    column(
                      found ??
                          _GroupList(
                            groups: groups,
                            onOpen: (g) =>
                                _push(context, SettingsGroupScreen(group: g)),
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
    required Widget? found,
  }) {
    final d = KDensity.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 9,
          child: ExcludeSemantics(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                d.pageInsets.left,
                d.safeTop(context),
                d.gap * 2,
                24,
              ),
              child: ValueListenableBuilder<SettingsGroup?>(
                valueListenable: _aimed,
                builder: (context, aimed, _) =>
                    _GroupSign(group: aimed ?? groups.first),
              ),
            ),
          ),
        ),
        Expanded(
          flex: 11,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              0,
              0,
              d.pageInsets.right,
              d.bottomOf(context) + 90,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: d.safeTop(context), bottom: 12),
                  child: Text(
                    context.l10n.navSettings,
                    style: Theme.of(context).textTheme.headlineLarge,
                  ),
                ),
                // SUB-002: the account place, hidden until M13.
                const KinolunePlusAccountSlot(),
                search,
                if (_query.text.trim().isEmpty &&
                    Services.of(context).sources.isEmpty)
                  const _FirstSourceButton(),
                found ??
                    _GroupList(
                      groups: groups,
                      onAim: (g) => _aimed.value = g,
                      onOpen: (g) =>
                          _push(context, SettingsGroupScreen(group: g)),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The groups on the left, the chosen group (or the search results) on
  /// the right; each pane scrolls by itself.
  Widget _twoPanes(
    BuildContext context, {
    required Widget search,
    required List<SettingsGroup> groups,
    required SettingsGroup selected,
    required Widget content,
  }) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final bottom = d.bottomOf(context) + 90;
    // DSN-053: one calm column in the middle of a wide window. The panes
    // themselves reach its edges, so the wheel turns them from there too.
    return LayoutBuilder(
      builder: (context, box) {
        final side = math.max(0.0, (box.maxWidth - _panesWidth) / 2);
        final left = side + d.pageInsets.left;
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
                            const KinolunePlusAccountSlot(),
                            search,
                            _GroupList(
                              groups: groups,
                              selected: selected,
                              onOpen: (g) {
                                if (_query.text.isNotEmpty) _query.clear();
                                setState(() => _selected = g);
                              },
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
                // A new group or the search starts at the top.
                child: KeyedSubtree(
                  key: ValueKey<Object>(_query.text.isEmpty ? selected : 0),
                  child: SingleChildScrollView(
                    key: const ValueKey('settings-content'),
                    padding: EdgeInsets.fromLTRB(
                      0,
                      d.safeTop(context),
                      side + d.pageInsets.right,
                      bottom,
                    ),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: content,
                      ),
                    ),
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
}

/// A group on its own page: phones, TV, narrow windows (DSN-029).
class SettingsGroupScreen extends StatelessWidget {
  const SettingsGroupScreen({super.key, required this.group});

  final SettingsGroup group;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    return Scaffold(
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        child: SingleChildScrollView(
          key: const ValueKey('settings-content'),
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            d.pageInsets.top,
            d.pageInsets.right,
            d.bottomOf(context) + 90,
          ),
          child: Align(
            // On a tablet in the middle, as the list it was opened from.
            alignment: d.isPhone ? Alignment.topCenter : Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      if (!d.isTv) ...[
                        IconButton(
                          tooltip: l.commonBack,
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: const BackButtonIcon(),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            group.title(l),
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: d.isTv ? 12 : 16),
                  _GroupBody(
                    group: group,
                    entries: _settingsEntries(context),
                    header: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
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
    this.onAim,
  });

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
          selected: groups.indexOf(selected!),
          radius: d.controlRadius + 4,
          children: [
            for (final g in groups)
              _GroupTile(
                group: g,
                selected: g == selected,
                onTap: () => onOpen(g),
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
              if (i > 0 && !d.isTv)
                Divider(
                  height: 1,
                  thickness: .5,
                  indent: 60,
                  color: KColors.stroke,
                ),
              _GroupTile(
                group: g,
                selected: selected == null ? null : g == selected,
                onTap: () => onOpen(g),
                onAim: onAim == null ? null : () => onAim!(g),
              ),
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
    final badge = d.isTv ? 40.0 : 34.0;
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
            margin: EdgeInsets.all(d.isTv ? tvPlaqueGap : 0),
            padding: EdgeInsets.symmetric(
              horizontal: d.isTv ? 12 - tvPlaqueGap : 12,
              vertical: d.isTv ? 12 - tvPlaqueGap : 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(d.controlRadius),
              color: plaque
                  ? KColors.focusFill
                  : focused
                  ? KColors.overlay(.09)
                  : KColors.overlay(0),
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
                        child: Text(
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
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: ink,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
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

/// The group under the remote, large: its sign on a quiet disc of dark
/// glass, its name and what is inside. No ring: that one is the main action
/// and its progress, and the brightest thing here is the row in focus.
class _GroupSign extends StatelessWidget {
  const _GroupSign({required this.group});

  final SettingsGroup group;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    const disc = 104.0;
    return AnimatedSwitcher(
      duration: PaMotion.of(context).fast,
      layoutBuilder: (current, before) =>
          Stack(alignment: Alignment.topLeft, children: [...before, ?current]),
      child: Column(
        key: ValueKey(group),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Air over the sign: long words of a larger interface take it.
          Flexible(
            child: SizedBox(height: MediaQuery.sizeOf(context).height * .14),
          ),
          SizedBox.square(
            dimension: disc,
            child: PaSpectralEdge(
              radius: disc,
              light: PaEdgeLight.quiet,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: KColors.lens,
                ),
                child: Icon(group.icon, size: 42, color: KColors.onArt),
              ),
            ),
          ),
          const SizedBox(height: 22),
          Text(group.title(l), style: theme.textTheme.displayMedium),
          const SizedBox(height: 6),
          Text(
            group.subtitle(l),
            style: theme.textTheme.bodyLarge?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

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
          title: group.title(l),
          child: SettingsAdvancedScope(
            open: more,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (header) ...[
                  Semantics(
                    header: true,
                    child: Text(
                      group.title(l),
                      key: const ValueKey('settings-group-title'),
                      style: theme.textTheme.headlineLarge,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(group.subtitle(l), style: theme.textTheme.bodyMedium),
                  SizedBox(height: d.isTv ? 14 : 18),
                ],
                for (final (i, e) in basic)
                  KeyedSubtree(key: ValueKey(i), child: e.child),
                if (hidden.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(bottom: d.isTv ? 18 : 24),
                    child: KPanel(
                      borderRadius: BorderRadius.circular(d.panelRadius * .75),
                      // The row's icon and title sit in the same columns as
                      // the rows of the sections above (section padding).
                      padding: EdgeInsets.symmetric(
                        horizontal: d.isTv ? 16 : 18,
                        vertical: 6,
                      ),
                      child: SettingsSwitchTile(
                        key: const ValueKey('settings-advanced'),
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

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final found = [
      for (final (i, e) in entries.indexed)
        if (e.matches(query, l)) KeyedSubtree(key: ValueKey(i), child: e.child),
    ];
    if (found.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(
          l.settingsSearchEmpty(shown),
          key: const ValueKey('settings-search-empty'),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      );
    }
    // The search finds every setting: rare rows of a section included.
    return SettingsAdvancedScope(
      open: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: found,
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
          l.profilesSectionSubtitle,
          if (services.achievements.view != AchievementsView.none)
            l.achievementsTitle,
          l.profilesSwitch,
          l.profilesManage,
          l.profilesPickerOnStart,
          l.profilesAppLock,
          l.profilesSearchLock,
        ],
      ),
    _Entry(
      SettingsGroup.library,
      const _LibrarySection(),
      terms: [
        l.settingsLibrarySourcesTitle,
        l.sourcesManage,
        l.addSourceTitle,
        l.settingsScanNow,
        for (final s in services.sources) s.name,
      ],
    ),
    // SRV-021: the own Kinolune server — folders, scans, status.
    if (services.serverSetup != null || services.serverFamily != null)
      _Entry(
        SettingsGroup.library,
        const ServerSettingsSection(),
        terms: [
          l.settingsServerTitle,
          l.settingsServerSubtitle,
          'Kinolune',
          l.serverManageAddFolder,
          l.serverManageRescanAll,
          l.settingsServerFamily,
          for (final s in services.managedSources)
            if (s.type.ownServer) s.name,
        ],
      ),
    _Entry(
      SettingsGroup.interface,
      const _LanguageSection(),
      terms: [
        l.settingsLanguageTitle,
        l.settingsLanguageBasicSubtitle,
        l.settingsLanguagesSound,
        l.tracksAudioLanguage,
        l.tracksSubtitleLanguage,
      ],
    ),
    // DSN-030: «Уменьшить прозрачность» for the v2 glass.
    // TV-005: a computer as a TV.
    if (services.tvMode.supported)
      _Entry(
        SettingsGroup.interface,
        const TvModeSettingsSection(),
        terms: [
          l.tvModeTitle,
          l.tvModeSubtitle,
          l.tvModeOpen,
          l.tvModeOnStart,
          l.tvModeSize,
          'Big Picture',
        ],
      ),
    _Entry(
      SettingsGroup.interface,
      const AppearanceSettingsSection(),
      terms: [
        l.settingsAppearanceTitle,
        l.settingsReduceTransparency,
        l.settingsReduceTransparencySubtitle,
        // UI-068.
        l.settingsDimWatched,
        l.settingsDimWatchedSubtitle,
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
        terms: [
          l.settingsHapticsTitle,
          l.settingsHapticsSubtitle,
          l.settingsHapticsIntensity,
          if (services.filmHaptics.supported.value) ...[
            l.settingsHapticsFilm,
            l.settingsHapticsFilmSubtitle,
            l.settingsHapticsFilmLoudOnly,
          ],
        ],
      ),
    // UI-065: interface sounds where the device plays them (Android).
    if (services.uiSounds.supported)
      _Entry(
        SettingsGroup.interface,
        const UiSoundsSettingsSection(),
        terms: [
          l.settingsUiSoundsTitle,
          l.settingsUiSoundsSubtitle,
          l.settingsUiSoundsSwitchSubtitle,
        ],
      ),
    _Entry(
      SettingsGroup.devices,
      const _DevicesSection(),
      terms: [
        l.settingsDevicesTitle,
        l.settingsDevicesSubtitle,
        l.devicesTitle,
      ],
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
        terms: [
          l.offlineSettingsTitle,
          l.offlineSettingsSubtitle,
          l.offlineSettingsFolder,
          l.offlineSettingsWifiOnly,
          l.offlineSettingsDeleteWatched,
        ],
      ),
    _Entry(
      SettingsGroup.about,
      const _AboutSection(),
      terms: [
        l.settingsUpdatesAboutTitle,
        l.settingsAboutTitle,
        l.settingsAboutApp(kAppName),
        l.settingsOnboarding,
        l.healthSettingsTile,
        l.healthSettingsTileSubtitle,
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
        'OpenSubtitles',
        l.settingsContinuousPlayback,
        l.settingsSkipInterval,
        l.settingsSkipSegments,
        l.settingsTrickplay,
        l.settingsTakeoverPause,
        l.settingsFrameRateMatch,
        l.settingsResolutionMatch,
        l.settingsDynamicRangeMatch,
        // BUG-064: PLAY-AND-004 sound output and PLAY-AND-003 player.
        l.settingsAudioOutput,
        l.settingsAudioOutputAuto,
        l.settingsAudioOutputDecode,
        'passthrough',
        'Dolby',
        'DTS',
        l.settingsAndroidPlayer,
        l.settingsAndroidPlayerStandard,
        l.settingsAndroidPlayerMedia3,
        'Media3',
        'ExoPlayer',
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
        l.eqTitle,
        l.settingsMusicLyricsOnline,
      ],
    ),
    // MUS-015: Last.fm and ListenBrainz.
    _Entry(
      SettingsGroup.playback,
      const ScrobbleSettingsSection(),
      advanced: true,
      terms: [l.scrobbleTitle, 'Last.fm', 'ListenBrainz'],
    ),
    _Entry(
      SettingsGroup.library,
      const _MetadataSection(),
      advanced: true,
      terms: [
        l.settingsMetadataTitle,
        'TMDB',
        'TheTVDB',
        'Fanart.tv',
        l.settingsTmdbKeyLabel,
        l.settingsMetadataLanguage,
        l.settingsAnimeDbTitle,
        l.settingsAnimeFrameSearch,
        l.settingsHashDatasetTitle,
        l.settingsTitleTranslation,
        l.settingsExtraProvidersTitle,
        l.settingsAiTitle,
        'LLM',
        'Ollama',
      ],
    ),
    // NET-006: RSA keys of SFTP sources (RUSTSEC-2023-0071).
    if (!reducedSources)
      _Entry(
        SettingsGroup.library,
        const _NetworkSection(),
        advanced: true,
        terms: [
          l.settingsNetworkTitle,
          l.settingsNetworkSubtitle,
          l.settingsSshRsaKeys,
          'SFTP',
        ],
      ),
    // UI-053: servers that are not sources and «Состояние подключений».
    _Entry(
      SettingsGroup.library,
      const ConnectionSettingsSection(),
      advanced: true,
      terms: [
        l.availabilitySettingsTitle,
        l.availabilitySettingsTile,
        l.availabilitySettingsTileSubtitle,
      ],
    ),
    // SYNC-011: Trakt sign-in, sync, the user's own Trakt app.
    if (services.trakt != null)
      _Entry(
        SettingsGroup.devices,
        const TraktSettingsSection(),
        advancedParts: [l.traktOwnClientTitle],
        terms: [
          'Trakt',
          l.traktSignIn,
          l.traktSyncNow,
          l.traktOwnClientTitle,
          'scrobble',
        ],
      ),
    _Entry(
      SettingsGroup.twitch,
      const _TwitchSection(),
      terms: [
        l.settingsTwitchTitle,
        'Twitch',
        l.settingsShowTwitch,
        l.settingsTwitchLiveNotifications,
        l.twitchArchiveSettings,
        l.twitchChatPauseAnimations,
        l.twitchHistorySettings,
        l.twitchHistoryTitle,
      ],
    ),
    // UI-035: where uploads to «Личное» go.
    if (services.filesControl != null)
      _Entry(
        SettingsGroup.library,
        const PersonalStorageSettingsSection(),
        advanced: true,
        terms: [l.filesStorageTitle, l.filesStorageHint],
      ),
    if (ExperimentalSettingsSection.offered(services))
      _Entry(
        SettingsGroup.about,
        const ExperimentalSettingsSection(),
        advanced: true,
        terms: [
          l.settingsExperimentalTitle,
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
        l.settingsStorageSubtitle,
        l.settingsImageCache,
        l.settingsImageCacheLimit,
        l.settingsImageCacheClear,
      ],
    ),
    // LIB-032: on-device personal picks.
    _Entry(
      SettingsGroup.profile,
      const RecommendationsSettingsSection(),
      terms: [
        l.settingsRecommendationsTitle,
        l.settingsRecommendationsSubtitle,
        l.settingsRecommendationsSwitch,
        l.settingsRecommendationsSwitchSubtitle,
      ],
    ),
    _Entry(
      SettingsGroup.profile,
      const _PrivacySection(),
      advanced: true,
      terms: [
        l.settingsPrivacyTitle,
        if (services.installCount != null) l.settingsInstallCount,
        l.settingsPrivacySecrets,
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
          l.settingsDiagnosticsSubtitle,
          l.settingsDiagnosticsKeep,
          l.statusSettingsTile,
          l.settingsDiagnosticsExport,
          l.settingsDiagnosticsClear,
        ],
      ),
  ];
}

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
          subtitle: l.profilesSectionSubtitle,
          children: [
            if (active != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    ProfileAvatar.of(active, size: 44),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            profileName(l, active),
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            profileSummary(l, active, active: true),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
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
            if (ctl.restricted)
              Text(
                l.profilesRestrictedNote,
                style: Theme.of(context).textTheme.bodySmall,
              ),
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
      subtitle: l.settingsSourcesSubtitle(kAppName),
      children: [
        if (services.sources.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              l.settingsNoSources,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        for (final s in services.sources) _SourceTile(source: s),
        SettingsTile(
          icon: Icons.tune,
          title: l.sourcesManage,
          subtitle: l.sourcesManageSubtitle,
          onTap: () => _push(context, const SourcesScreen()),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: KButton(
            label: l.addSourceTitle,
            icon: Icons.add,
            primary: services.sources.isEmpty,
            onPressed: () => showAddSourceDialog(context),
          ),
        ),
        const SizedBox(height: 16),
        const _ScanStatus(),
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
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final smb = source.kind == SourceKind.smb;
    final l = context.l10n;
    return SettingsTile(
      icon: smb ? Icons.lan_outlined : Icons.folder_outlined,
      title: smb ? '${source.name}  ${l.settingsSourceSmbSuffix}' : source.name,
      subtitle: [
        displayFilePath(l, playlistDisplay(source.path)),
        if (source.username != null) l.settingsSourceUser(source.username!),
      ].join('  ·  '),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // UI-053: the monitor's status of the source.
          SourceAvailabilityDot(sourceId: source.id),
          IconButton(
            tooltip: l.settingsScanSource,
            onPressed: services.scanning
                ? null
                : () => services.scan(sourceId: source.id),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: l.settingsRemoveSource,
            onPressed: () async {
              final ok = await showKDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: Text(l.settingsRemoveSourceTitle),
                  content: Text(
                    [
                      l.settingsRemoveSourceBody(source.name),
                      // BUG-234: only network sources have downloads.
                      if (source.kind != SourceKind.localFolder)
                        l.sourcesRemoveDownloads,
                    ].join('\n\n'),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: Text(l.commonCancel),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(l.settingsRemove),
                    ),
                  ],
                ),
              );
              if (ok == true) await services.deleteSource(source.id);
            },
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
    );
  }
}

/// Automatic recognition (LIB-024): when the sources were last checked by
/// themselves and whether recognition still runs or how much waits.
class _AutoRecognitionStatus extends StatelessWidget {
  const _AutoRecognitionStatus({required this.status});

  final ValueListenable<RecognitionStatus?> status;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return ValueListenableBuilder<RecognitionStatus?>(
      valueListenable: status,
      builder: (context, s, _) {
        if (s == null) return const SizedBox.shrink();
        final String check;
        final at = s.lastCheck;
        if (at == null) {
          check = l.settingsAutoCheckNotYet;
        } else if (s.lastCheckError != null) {
          check = l.settingsAutoCheckFailed(s.lastCheckError!);
        } else {
          final ago = DateTime.now().difference(at);
          final String when;
          if (ago < const Duration(minutes: 1)) {
            when = l.settingsAutoCheckJustNow;
          } else if (ago < const Duration(hours: 1)) {
            when = l.settingsAutoCheckMinutesAgo(ago.inMinutes);
          } else {
            when = MaterialLocalizations.of(context)
                .formatTimeOfDay(TimeOfDay.fromDateTime(at));
          }
          check = l.settingsAutoCheckLast(when);
        }
        final progress = s.progress;
        final String recognition;
        if (s.running && progress != null) {
          recognition = scanStatusText(l, progress);
        } else if (s.running) {
          recognition = l.settingsRecognitionRunning;
        } else if (s.waiting > 0) {
          recognition = l.settingsRecognitionWaiting(s.waiting);
        } else {
          recognition = l.settingsRecognitionDone;
        }
        final style = theme.textTheme.bodySmall;
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l.settingsLibraryAutoHint, style: style),
              const SizedBox(height: 6),
              Text(
                check,
                key: const ValueKey('settings-auto-check'),
                style: style,
              ),
              Text(
                recognition,
                key: const ValueKey('settings-recognition-status'),
                style: style,
              ),
              if (s.running && s.waiting > 0 && progress == null)
                Text(l.settingsRecognitionWaiting(s.waiting), style: style),
              if (!s.running && s.worksFailed > 0)
                Text(l.settingsRecognitionRetry(s.worksFailed), style: style),
            ],
          ),
        );
      },
    );
  }
}

/// "Scan now" with the progress of the running scan.
class _ScanStatus extends StatelessWidget {
  const _ScanStatus();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final p = services.scanProgress;
    final theme = Theme.of(context);
    final l = context.l10n;
    final String status;
    if (p == null) {
      status = l.settingsScanNever;
    } else if (services.scanning) {
      status = scanStatusText(l, p);
    } else if (p.error != null) {
      status = l.settingsScanFailed(p.error!);
    } else {
      status = l.settingsScanUpToDate(p.filesFound);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // DSN-051: no paragraph about scanning here; the section's own
        // subtitle says it, and the line below says what happens by itself.
        // LIB-024: recognition runs on its own; the button stays.
        _AutoRecognitionStatus(status: services.recognitionStatus),
        const SizedBox(height: 10),
        Row(
          children: [
            KButton(
              label: services.scanning ? l.settingsScanning : l.settingsScanNow,
              icon: Icons.sync,
              onPressed: services.scanning || services.sources.isEmpty
                  ? null
                  : () => services.scan(),
            ),
            const SizedBox(width: 16),
            Expanded(child: Text(status, style: theme.textTheme.bodySmall)),
          ],
        ),
        if (p != null && services.scanning) ...[
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (p.total ?? 0) == 0 ? null : p.processed / p.total!,
              minHeight: 6,
            ),
          ),
          if (p.currentPath != null) ...[
            const SizedBox(height: 6),
            Text(
              p.currentPath!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall,
            ),
          ],
        ],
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
      subtitle: l.settingsPlaybackSubtitle,
      children: [
        ValueListenableBuilder(
          valueListenable: services.subtitleSettings,
          builder: (context, settings, _) => SettingsTile(
            icon: Icons.subtitles_outlined,
            title: l.subtitlesStyleTitle,
            subtitle: settings.useSystemStyle
                ? l.subtitlesSummarySystem
                : l.subtitlesSummaryCustom,
            onTap: () => _push(context, const SubtitleSettingsScreen()),
          ),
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
        if (currentDesktopOs == DesktopOs.windows ||
            currentDesktopOs == DesktopOs.macos ||
            currentDesktopOs == DesktopOs.linux &&
                WindowDisplayMatcher.available)
          monitorFrameRateTile(context)
        else if (FormFactorScope.of(context) == FormFactor.tv)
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
        if (services.sync.available &&
            FormFactorScope.of(context) != FormFactor.phone)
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
        if (services.sync.available &&
            FormFactorScope.of(context) == FormFactor.desktop &&
            currentDesktopOs == DesktopOs.macos)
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
      subtitle: l.settingsShowsSubtitle,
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
      subtitle: l.settingsMusicSubtitle,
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
            subtitle: l.settingsMusicExclusiveSubtitle,
            value: profile.exclusive,
            onChanged: (v) => services.setMusicAudio(exclusive: v),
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
      subtitle: l.settingsDevicesSubtitle,
      children: [
        // UI-053: sync through a channel that is down waits.
        const SyncPausedPlate(),
        SettingsTile(
          icon: Icons.devices,
          title: l.devicesTitle,
          subtitle: l.settingsDevicesCount(
            services.sync.devices().where((d) => !d.thisDevice).length,
          ),
          onTap: () => _push(context, const DevicesScreen()),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- metadata

/// The TMDB key and the metadata language.
class _MetadataSection extends StatefulWidget {
  const _MetadataSection();

  @override
  State<_MetadataSection> createState() => _MetadataSectionState();
}

class _MetadataSectionState extends State<_MetadataSection> {
  final _key = TextEditingController();
  bool _loaded = false;
  bool _obscure = true;

  /// The kept key was not read (yet): an empty field does not mean there is
  /// none (BUG-259).
  bool _unread = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    unawaited(
      _read(Services.read(context))
          .catchError((Object _) {}, test: (e) => e is SecureStoreException),
    );
  }

  Future<void> _read(AppServices services) async {
    final k = await services.tmdbKey();
    _unread = false;
    if (mounted && k != null && _key.text.isEmpty) {
      setState(() => _key.text = k);
    }
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
      subtitle: l.settingsTmdbSubtitle(kAppName),
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _key,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: l.settingsTmdbKeyLabel,
                  suffixIcon: IconButton(
                    tooltip: _obscure ? l.commonShow : l.commonHide,
                    onPressed: () => setState(() => _obscure = !_obscure),
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            KButton(
              label: l.commonSave,
              onPressed: () async {
                final services = Services.read(context);
                final saved = await saveSecret(context, () async {
                  if (_unread) await _read(services);
                  // Closed meanwhile: the fields were not filled.
                  if (!mounted) return;
                  await services.setTmdbKey(_key.text);
                });
                if (!context.mounted || !saved) return;
                _say(
                  context,
                  _key.text.trim().isEmpty
                      ? l.settingsTmdbKeyRemoved
                      : l.settingsTmdbKeySaved,
                );
              },
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          '${l.settingsTmdbHint} ${l.commonTmdbNotice}',
          style: theme.textTheme.labelSmall,
        ),
        const SizedBox(height: 8),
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
        // META-030: the anime database and its daily update.
        const AnimeDbSettings(),
        // META-022: the open dataset of file hashes.
        const HashDatasetSettings(),
        // META-041: titles translated on the device for the search.
        const TitleTranslationSettings(),
        // META-012: the optional TheTVDB and Fanart.tv keys.
        const _ExtraProviderKeys(),
        // META-011: the optional AniDB account, desktops only.
        if (AppServices.anidbAvailable) const _AnidbAccount(),
        // META-020: the opt-in LLM fallback of recognition.
        const AiFallbackSettingsForm(),
      ],
    );
  }
}

/// The user's own TheTVDB key and personal Fanart.tv key (META-012). Both
/// are optional: TVmaze, Fanart.tv (with the app's project key) and the
/// OpenSubtitles fingerprint lookup work without them.
class _ExtraProviderKeys extends StatefulWidget {
  const _ExtraProviderKeys();

  @override
  State<_ExtraProviderKeys> createState() => _ExtraProviderKeysState();
}

class _ExtraProviderKeysState extends State<_ExtraProviderKeys> {
  final _tvdb = TextEditingController();
  final _tvdbPin = TextEditingController();
  final _fanart = TextEditingController();
  bool _loaded = false;

  /// As in [_MetadataSectionState]: empty fields do not mean no keys.
  bool _unread = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    unawaited(
      _read(Services.read(context))
          .catchError((Object _) {}, test: (e) => e is SecureStoreException),
    );
  }

  Future<void> _read(AppServices services) async {
    final k = await services.extraProviderKeys();
    _unread = false;
    if (!mounted) return;
    setState(() {
      if (_tvdb.text.isEmpty) _tvdb.text = k.tvdb ?? '';
      if (_tvdbPin.text.isEmpty) _tvdbPin.text = k.tvdbPin ?? '';
      if (_fanart.text.isEmpty) _fanart.text = k.fanart ?? '';
    });
  }

  @override
  void dispose() {
    _tvdb.dispose();
    _tvdbPin.dispose();
    _fanart.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    Widget field(TextEditingController c, String label, String hint, Key key) =>
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: TextField(
            key: key,
            controller: c,
            obscureText: true,
            decoration: InputDecoration(
              labelText: label,
              helperText: hint,
              helperMaxLines: 4,
            ),
            maxLines: 1,
          ),
        );
    return Padding(
      key: const ValueKey('settings-extra-providers'),
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l.settingsExtraProvidersTitle,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(l.settingsExtraProvidersHint, style: theme.textTheme.labelSmall),
          field(
            _tvdb,
            l.settingsTvdbKeyLabel,
            l.settingsTvdbHint,
            const ValueKey('settings-tvdb-key'),
          ),
          field(
            _tvdbPin,
            l.settingsTvdbPinLabel,
            l.settingsTvdbPinHint,
            const ValueKey('settings-tvdb-pin'),
          ),
          field(
            _fanart,
            l.settingsFanartKeyLabel,
            l.settingsFanartHint,
            const ValueKey('settings-fanart-key'),
          ),
          const SizedBox(height: 10),
          KButton(
            key: const ValueKey('settings-extra-keys-save'),
            label: l.commonSave,
            onPressed: () async {
              final services = Services.read(context);
              final saved = await saveSecret(context, () async {
                if (_unread) await _read(services);
                if (!mounted) return;
                await services.setExtraProviderKeys(
                  tvdb: _tvdb.text,
                  tvdbPin: _tvdbPin.text,
                  fanart: _fanart.text,
                );
              });
              if (!context.mounted || !saved) return;
              _say(context, l.settingsExtraKeysSaved);
            },
          ),
        ],
      ),
    );
  }
}

/// The user's AniDB account (META-011): with it the desktop recognises
/// anime by the file's ed2k hash through AniDB, and the hash wins over the
/// name. Optional; kept in the secure store.
class _AnidbAccount extends StatefulWidget {
  const _AnidbAccount();

  @override
  State<_AnidbAccount> createState() => _AnidbAccountState();
}

class _AnidbAccountState extends State<_AnidbAccount> {
  final _user = TextEditingController();
  final _password = TextEditingController();
  bool _loaded = false;

  /// The kept account was not read (yet): empty fields do not mean there is
  /// none (BUG-259).
  bool _unread = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    unawaited(
      _read(Services.read(context))
          .catchError((Object _) {}, test: (e) => e is SecureStoreException),
    );
  }

  Future<void> _read(AppServices services) async {
    final a = await services.anidbAccount();
    _unread = false;
    if (!mounted) return;
    setState(() {
      if (_user.text.isEmpty) _user.text = a.user ?? '';
      if (_password.text.isEmpty) _password.text = a.password ?? '';
    });
  }

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = context.l10n;
    return Padding(
      key: const ValueKey('settings-anidb'),
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.settingsAnidbTitle, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(l.settingsAnidbHint, style: theme.textTheme.labelSmall),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: TextField(
              key: const ValueKey('settings-anidb-user'),
              controller: _user,
              autocorrect: false,
              decoration: InputDecoration(labelText: l.settingsAnidbUser),
              maxLines: 1,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: TextField(
              key: const ValueKey('settings-anidb-password'),
              controller: _password,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: l.settingsAnidbPassword),
              maxLines: 1,
            ),
          ),
          const SizedBox(height: 10),
          KButton(
            key: const ValueKey('settings-anidb-save'),
            label: l.commonSave,
            onPressed: () async {
              final services = Services.read(context);
              final saved = await saveSecret(context, () async {
                if (_unread) await _read(services);
                // Closed meanwhile: the fields were not filled.
                if (!mounted) return;
                await services.setAnidbAccount(
                  user: _user.text,
                  password: _password.text,
                );
              });
              if (!saved || !context.mounted) return;
              final cleared =
                  _user.text.trim().isEmpty || _password.text.isEmpty;
              _say(
                context,
                cleared ? l.settingsAnidbRemoved : l.settingsAnidbSaved,
              );
            },
          ),
        ],
      ),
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
        final options = <(Locale?, String)>[
          (null, l.settingsLanguageSystem),
          (const Locale('en'), l.settingsLanguageEnglish),
          (const Locale('ru'), l.settingsLanguageRussian),
          (const Locale('uk'), l.settingsLanguageUkrainian),
          if (kDebugMode || current == kPseudoLocale)
            (kPseudoLocale, l.settingsLanguagePseudo),
        ];
        return SettingsSection(
          key: const ValueKey('settings-section-language'),
          icon: Icons.language,
          title: l.settingsLanguageTitle,
          subtitle: l.settingsLanguageBasicSubtitle,
          children: [
            for (final (locale, name) in options)
              SettingsTile(
                icon: locale == current
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                title: name,
                selected: locale == current,
                onTap: () => services.setLocale(locale),
                trailing: const SizedBox.shrink(),
              ),
            // PLAY-004: audio and subtitle languages and the sound
            // processing of the profile (UI-041: basic, next to the
            // interface language).
            SettingsTile(
              key: const ValueKey('settings-languages-sound'),
              icon: Icons.translate,
              title: l.settingsLanguagesSound,
              subtitle: l.settingsLanguagesSoundSubtitle,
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
      subtitle: l.settingsNetworkSubtitle,
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: services.sshRsaKeys,
          builder: (context, on, _) => SettingsSwitchTile(
            key: const ValueKey('settings-ssh-rsa-keys'),
            icon: Icons.key_outlined,
            title: l.settingsSshRsaKeys,
            subtitle: l.settingsSshRsaKeysSubtitle,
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
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-twitch'),
      icon: Icons.live_tv_outlined,
      title: l.settingsTwitchTitle,
      subtitle: l.settingsTwitchSubtitle,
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
              value: live.enabled,
              onChanged: live.setEnabled,
            );
          },
        ),
        // TWI-050: quiet hours, while live notifications are on.
        LiveQuietHoursTiles(live: services.liveNotifications),
        // TWI-019: folders, quotas, file names and import of downloads and
        // recordings (full builds; never for a profile without Streams).
        if (AppFlavor.twitchArchive &&
            services.visibleArchive != null &&
            !services.profileControl.twitchHidden)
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
    return Padding(
      key: const ValueKey('settings-twitch-account'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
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
                  style: theme.textTheme.titleSmall,
                ),
                Text(
                  account == null
                      ? l.settingsTwitchAccountSignedOutHint
                      : l.twitchSignedInAs(account.login),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          if (account != null) ...[
            IconButton(
              key: const ValueKey('settings-twitch-account-refresh'),
              tooltip: l.twitchAccountRefresh,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => twitch.refreshAccount(force: true),
            ),
            TextButton(
              key: const ValueKey('settings-twitch-sign-out'),
              onPressed: () => unawaited(signOutOfTwitch(context)),
              child: Text(l.settingsTwitchAccountSignOut),
            ),
          ] else
            TextButton(
              key: const ValueKey('settings-twitch-sign-in'),
              onPressed: () => showTwitchSignIn(context),
              child: Text(l.twitchSignIn),
            ),
        ],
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
        Text(
          installCount == null
              ? l.settingsPrivacyBody(kAppName)
              : l.settingsPrivacyBodyCounted(kAppName),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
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
          url: kPrivacyPolicyUrl,
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------- about

class _AboutSection extends StatelessWidget {
  const _AboutSection();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsSection(
      key: const ValueKey('settings-section-about'),
      icon: Icons.info_outline,
      title: l.settingsUpdatesAboutTitle,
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
          subtitle: l.settingsAboutSubtitle(kBuildVersion),
          onTap: () => _push(context, const AboutScreen()),
        ),
        // UI-004: the first-run setup, again.
        SettingsTile(
          key: const ValueKey('settings-onboarding'),
          icon: Icons.assistant_outlined,
          title: l.settingsOnboarding,
          subtitle: l.settingsOnboardingSubtitle,
          onTap: () => openOnboarding(context),
        ),
      ],
    );
  }
}
