// SPDX-License-Identifier: MPL-2.0
//
// Adaptive navigation (UI-002; 01 §2.5–2.6, §4.3, §4.10 п.4). The chrome
// follows the window size class (breakpoints.dart), not the device:
// * compact (< 600) — bottom tabs «Home · Library · Twitch · Music · Personal ·
//   Search»; Library holds Movies and TV Shows, profile and settings sit
//   behind the avatar on Home;
// * wider windows (computers and tablets) — a bar of glass that floats over
//   the page at the top (DSN-053); from 1024 the user may choose the compact
//   Apple-like sidebar (DSN-035) instead, which can shrink to icons;
// * Android TV — top menu, D-pad focus; moving focus along the menu switches
//   the section (tvOS tab bar behaviour), Back goes up to the menu, then Home.
// The Twitch section is hidden unless enabled in Settings, and for
// restricted profiles (UI-015); Music when a profile's folder white list
// leaves no tracks. Settings of a restricted profile and Search with Search
// Lock show a PIN pad instead of their pages (profile_locks.dart).
// TWI-051: a minimized Twitch live stream floats over every section
// (twitch_mini_player.dart); not on TV.
//
// DSN-030, DSN-053 (docs/design/design-system-v3.md): the chrome is drops of
// dark optical glass over the page, one surface each. The destinations are
// the same as before: nothing moved deeper.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaFold, PaGlass, PaGlassLevel, PaMotion;
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../cast/cast_controller.dart';
import '../cast/cast_ui.dart';
import '../files/files_controller.dart' show UploadRequest;
import '../files/library_upload.dart';
import '../files/share_intake.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../network/network_panel.dart';
import '../os_update/os_update_ui.dart';
import '../offline/offline_downloads.dart';
import '../offline/offline_ui.dart' show formatOfflinePercent;
import '../personal/personal_screen.dart';
import '../screens/detail_sections.dart' show GlassBackButton;
import '../screens/downloads_screen.dart';
import '../screens/home_screen.dart';
import '../screens/library_grid_screen.dart';
import '../screens/audiobooks/audiobooks_screen.dart';
import '../screens/music_screen.dart';
import '../screens/playback.dart';
import '../screens/search_screen.dart';
import '../screens/settings_screen.dart';
import '../integration/library.dart';
import '../remote/remote_controller.dart';
import '../remote/remote_ui.dart';
import '../services/app_services.dart';
import '../screens/twitch_screen.dart';
import '../screens/video_opening.dart';
import '../platform/android_tv.dart';
import '../platform/app_links.dart';
import '../platform/app_menu.dart';
import '../platform/form_factor.dart';
import '../platform/open_recent.dart';
import '../profiles/profile_avatar.dart';
import '../profiles/profile_locks.dart';
import '../start/first_frame.dart';
import '../theme/kinolune_theme.dart';
import '../tv_mode/entry/tv_mode_row.dart';
import '../tv_mode/home/tv_first_row.dart' show TvFirstRow;
import '../tv_mode/shell/tv_layout.dart';
import '../tv_mode/quick_menu/quick_menu.dart';
import '../tv_mode/tv_root.dart';
import '../twitch/twitch_mini_player.dart';
import '../widgets/focusable.dart';
import '../widgets/hidden_semantics.dart';
import '../widgets/k_panel.dart';
import '../widgets/logo.dart';
import '../widgets/popup_route_watch.dart';
import '../widgets/scan_status.dart';
import '../widgets/tv_focus.dart';
import '../widgets/unsaved_changes.dart';
import 'breakpoints.dart';
import 'film_route.dart' show FilmRoute;
import 'glass_nav_bar.dart';
import 'inline_title.dart';
import 'liquid_span.dart';
import 'mini_player_space.dart';
import 'phone_tab_bar.dart';
import 'section_active.dart';
import 'shell_bleed.dart';

enum Section {
  home(Icons.home_outlined, Icons.home_rounded),
  movies(Icons.movie_outlined, Icons.movie_rounded),
  shows(Icons.tv_outlined, Icons.tv_rounded),
  twitch(Icons.live_tv_outlined, Icons.live_tv_rounded),
  music(Icons.library_music_outlined, Icons.library_music_rounded),
  audiobooks(Icons.menu_book_outlined, Icons.menu_book_rounded),
  personal(Icons.folder_special_outlined, Icons.folder_special_rounded),
  search(Icons.search, Icons.search),
  settings(Icons.settings_outlined, Icons.settings_rounded);

  const Section(this.icon, this.selectedIcon);
  final IconData icon;
  final IconData selectedIcon;

  String label(AppLocalizations l) => switch (this) {
    home => l.navHome,
    movies => l.navMovies,
    shows => l.navShows,
    twitch => l.navTwitch,
    music => l.navMusic,
    audiobooks => l.navAudiobooks,
    personal => l.navPersonal,
    search => l.navSearch,
    settings => l.navSettings,
  };
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, this.initialSection = Section.home});

  final Section initialSection;

  /// How far the sidebar or the rail reaches into the window from the
  /// left (0: tabs, TV menu, no shell). Things floating over the pages
  /// (the update banner, DSN-034) centre on the content beside it.
  static final ValueNotifier<double> chromeLeft = ValueNotifier<double>(0);

  /// How far the floating bar reaches down below the status bar (DSN-053;
  /// 0: the sidebar, tabs, TV menu, no shell). The update card and the
  /// notices start under it, or they would cover Search and Settings.
  static final ValueNotifier<double> chromeTop = ValueNotifier<double>(0);

  /// The remote goes to the open section in the top menu of a TV, as at the
  /// start; false when there is no shell yet.
  static bool focusTvMenu() {
    final shell = AppShellState._current;
    shell?.menuFocus[shell.tab]!.requestFocus();
    return shell != null;
  }

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> with FirstFramePart {
  late Section _section = widget.initialSection;
  final _navKeys = {
    for (final s in Section.values) s: GlobalKey<NavigatorState>(),
  };

  /// DSN-040: the heroes' art drawn under the sidebar or rail.
  final _bleedHost = ShellBleedHost();
  late final _observers = {
    // A push from a link can land after the shell is gone (UI-022).
    for (final s in Section.values)
      s: _RebuildObserver(() {
        if (!mounted) return;
        barsBack.value = false;
        _syncScrolled();
        _services?.tvMode.quality.pageChanged();
        setState(() {});
      }, _focusAfterPop),
  };
  // DSN-034: sheets and menus of a section count as open popups too.
  final _popupWatch = {for (final s in Section.values) s: PopupRouteWatch()};
  final _videoOpening = {
    for (final s in Section.values) s: VideoOpeningWatch(),
  };
  final menuFocus = {
    for (final s in Section.values) s: FocusNode(debugLabel: 'menu-${s.name}'),
  };

  Section _lastLibrary = Section.movies;
  AppServices? _services;
  bool _showTwitch = false;
  bool _showMusic = true;

  Section get section => _section;

  /// The page is scrolled down: the floating bars step back (DSN-053).
  final barsBack = ValueNotifier<bool>(false);

  /// Pages of titles that want «Back» in the bar ([BarBack]).
  final _titlePages = BarBackPages();

  /// Such a page is on screen.
  bool get _titleOpen => _titlePages.any(
    (r) =>
        r.isActive &&
        r.isCurrent &&
        r.navigator == _navKeys[_section]!.currentState,
  );

  /// Something of the page runs under the bars: they get a shade.
  final barsOver = ValueNotifier<bool>(false);

  /// [barsOver] of the page that is on screen now.
  void _syncScrolled() {
    final top = _observers[_section]!.top;
    // A film still growing out of its poster leaves the words of the list in
    // sight beside it: their shade stays until the page covers them.
    if (barsOver.value && top is FilmRoute && top.isActive) {
      final a = top.animation;
      if (a != null && a.status == AnimationStatus.forward) {
        void grown(AnimationStatus status) {
          if (status == AnimationStatus.forward) return;
          a.removeStatusListener(grown);
          if (mounted) _syncScrolled();
        }

        a.addStatusListener(grown);
        return;
      }
    }
    // The page on top, not the one still leaving under it.
    final root = switch (top) {
      final ModalRoute<Object?> r when r.isActive => r.subtreeContext,
      _ => null,
    };
    final page = root == null ? null : _pageScrollable(root);
    barsOver.value =
        page != null && page.position.pixels > BarsStepBack.scrolledFrom;
  }

  /// The title of the phone's top bar (DSN-046).
  final inlineTitle = InlineTitleController();

  /// The minimized Twitch live stream (TWI-051).
  final twitchMini = TwitchMiniPlayerController();

  /// The height of the mini player, for the messages above it (BUG-292).
  final miniHeight = ValueNotifier<double?>(null);

  /// The height of the plate of a running scan in the corner of a computer's
  /// window: the pages end above it.
  final scanHeight = ValueNotifier<double?>(null);

  /// PLAY-AND-009: Watch Next and launcher links on Android TV.
  AndroidTvLauncher? _tv;
  ShareIntake? _share;
  LaunchLinks? _links;

  /// The navigator of section [s] (launcher links push onto it).
  NavigatorState? navigatorOf(Section s) => _navKeys[s]!.currentState;

  /// Whether the Twitch section is in the navigation (Settings toggle, not
  /// hidden for the profile).
  bool get showTwitch => _showTwitch;

  /// Whether the Music section is in the navigation (UI-015).
  bool get showMusic => _showMusic;

  /// Whether the Audiobooks section is in the navigation (MUS-018): only
  /// while the library has books.
  bool get showAudiobooks => _showBooks;
  bool _showBooks = false;

  /// Whether the Personal media section is in the navigation (UI-025):
  /// wherever the library can keep personal media.
  bool get showPersonal => _services?.personal != null;

  /// DSN-073: on a TV everybody in the room sees the bar; «Personal» is in it
  /// when the person wants so, and while it is open.
  bool get _personalInMenu =>
      !KDensity.of(context).isTv ||
      _section == Section.personal ||
      (_services?.tvMode.personalTab.value ?? false);

  void _onPersonalTab() => setState(() {});

  /// Sections of the sidebar, rail and TV menu, in order.
  List<Section> get menuSections => [
    Section.home,
    Section.movies,
    Section.shows,
    if (_showTwitch) Section.twitch,
    if (_showMusic && !_booksAlone) Section.music,
    if (_showBooks && !_booksWithMusic) Section.audiobooks,
    if (showPersonal && _personalInMenu) Section.personal,
    Section.search,
    Section.settings,
  ];

  /// DSN-071 (docs/design/tv-mode.md 9): on a TV the books are a shelf of
  /// «Music»; with books and no music the tab is «Books».
  bool get _booksWithMusic =>
      KDensity.of(context).isTv && _showMusic && _showBooks && _hasMusic;
  bool get _booksAlone => KDensity.of(context).isTv && _showBooks && !_hasMusic;

  static bool booksInMusic(BuildContext context) =>
      context.findAncestorStateOfType<AppShellState>()?._booksWithMusic ??
      false;

  /// The tab the open section belongs to.
  Section get tab => _section == Section.audiobooks && _booksWithMusic
      ? Section.music
      : _section;

  /// Until the library says otherwise.
  bool _hasMusic = true;
  StreamSubscription<bool>? _musicSub;

  void _watchMusic(AppServices services) {
    unawaited(_musicSub?.cancel());
    _musicSub = services.library
        .tracks()
        .map((t) => t.isNotEmpty)
        .distinct()
        .listen((has) {
          if (!mounted || has == _hasMusic) return;
          setState(() => _hasMusic = has);
        }, onError: (_) {});
  }

  void toggleTvMode() => _services?.tvMode.toggle();

  /// TV-005: the section [by] places further in the menu (a gamepad's
  /// bumpers); not under a dialog or the player.
  void stepSection(int by) {
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final all = menuSections;
    final to = (all.indexOf(_section) + by).clamp(0, all.length - 1);
    if (all[to] == _section) return;
    select(all[to]);
    if (KDensity.of(context).isTv) menuFocus[all[to]]!.requestFocus();
  }

  void select(Section s) {
    if (s == Section.twitch && !_showTwitch) s = Section.home;
    if (s == Section.music && !_showMusic) s = Section.home;
    if (s == Section.audiobooks && !_showBooks) s = Section.home;
    if (s == Section.personal && !showPersonal) s = Section.home;
    // Leaving Settings locks them again for a restricted profile.
    if (_section == Section.settings && s != Section.settings) {
      _services?.profileControl.relockSettings();
    }
    if (s == _section) _reselect(s);
    if (s != _section) _closeDownloads();
    // UI-065: another section is a page change (the TV menu selects on
    // focus, so this one replaces the focus tick).
    if (s != _section) {
      UiSounds.play(UiSound.page);
      VideoOpening.drop();
      _services?.tvMode.quality.pageChanged();
    }
    if (s == Section.movies || s == Section.shows) _lastLibrary = s;
    setState(() => _section = s);
    _openBars();
  }

  /// A page opens another section («All» at the end of a shelf). On a TV the
  /// focus would go to the old section of the menu, and the menu opens what
  /// it stands on (BUG-672): it goes into the new page.
  void openSection(Section s) {
    select(s);
    if (!KDensity.of(context).isTv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      menuFocus[tab]!.requestFocus();
      enterTvPage();
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  /// Another section is on screen: the bars open and take the shade of its
  /// page, not of the one that was left (DSN-053).
  void _openBars() {
    barsBack.value = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncScrolled();
    });
  }

  /// Settings at their first page, for a page to open from outside. A page
  /// with changes nobody saved stays, and the new one lies over it (BUG-733).
  /// Null behind the PIN of a restricted profile.
  NavigatorState? settingsRoot() {
    if (_section != Section.settings) select(Section.settings);
    return navigatorOf(Section.settings)
      ?..popUntil(UnsavedChangesScope.stopsAt);
  }

  /// BUG-025: tapping the section that is already selected (sidebar, rail,
  /// phone tab, TV menu, by pointer or by Enter / Space / OK) goes back to
  /// its root page, as in other media players; at the root it scrolls the
  /// page to the top. Other sections keep their pages; the player and
  /// dialogs live on the root navigator and are not touched.
  void _reselect(Section s) {
    final nav = _navKeys[s]!.currentState;
    if (nav == null) return;
    if (UnsavedChangesScope.holds(nav)) {
      nav.maybePop().ignore();
      return;
    }
    if (nav.canPop()) {
      // A popped route hands the focus to the page below; a menu item
      // activated by Enter / Space / OK keeps it (the next press scrolls
      // to the top, D-pad stays in the TV menu).
      final menu = FocusManager.instance.primaryFocus;
      final keep =
          menu != null &&
          menu is! FocusScopeNode &&
          !menu.ancestors.contains(nav.focusNode);
      nav.popUntil(UnsavedChangesScope.stopsAt);
      if (keep) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && menu.context != null) menu.requestFocus();
        });
      }
      return;
    }
    final scrollable = _pageScrollable(nav.context);
    if (scrollable == null) return;
    final position = scrollable.position;
    if (!position.hasContentDimensions ||
        position.pixels <= position.minScrollExtent) {
      return;
    }
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduceMotion) {
      position.jumpTo(position.minScrollExtent);
    } else {
      position
          .animateTo(
            position.minScrollExtent,
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeOutCubic,
          )
          .ignore();
    }
  }

  /// The main vertical scroll view of the page under [root]: the largest
  /// one on screen that can scroll (a page may hold smaller lists beside
  /// it; horizontal rows are skipped).
  static ScrollableState? _pageScrollable(BuildContext root) {
    ScrollableState? best;
    var bestArea = 0.0;
    void visit(Element e) {
      // Hidden tabs of a page (IndexedStack, Visibility, Offstage) keep
      // their scroll views laid out; they are not the page on screen.
      final w = e.widget;
      if ((w is TickerMode && !w.enabled) || (w is Offstage && w.offstage)) {
        return;
      }
      if (e is StatefulElement && e.state is ScrollableState) {
        final state = e.state as ScrollableState;
        final box = e.findRenderObject();
        if (axisDirectionToAxis(state.axisDirection) == Axis.vertical &&
            state.position.hasContentDimensions &&
            state.position.maxScrollExtent > state.position.minScrollExtent &&
            box is RenderBox &&
            box.hasSize) {
          final area = box.size.width * box.size.height;
          if (area >= bestArea) {
            best = state;
            bestArea = area;
          }
        }
      }
      e.visitChildElements(visit);
    }

    root.visitChildElements(visit);
    return best;
  }

  /// Each value asks the Search screen to put the focus in its field
  /// (UI-045: Ctrl/Cmd+K, «/», the menu's Search).
  final searchFocusRequests = ValueNotifier<int>(0);

  /// Opens Search at its root with the focus in the field.
  void openSearch() {
    if (_section == Section.search) {
      _navKeys[Section.search]!.currentState?.popUntil((r) => r.isFirst);
    } else {
      select(Section.search);
    }
    searchFocusRequests.value++;
  }

  /// Opens the Downloads screen (UI-018) over the current section.
  /// It is a place of its own in the menu, not a page of that section: the
  /// next section closes it (BUG-305), a second press does not stack it.
  void openDownloads() {
    final nav = _navKeys[_section]!.currentState;
    if (nav == null) return;
    final open = _downloads;
    if (open != null && open.isCurrent && open.navigator == nav) return;
    final route = MaterialPageRoute<void>(
      builder: (_) => const DownloadsScreen(),
    );
    _downloads = route;
    nav.push(route);
  }

  Route<void>? _downloads;

  /// Removed without a transition: the section it covers is leaving the
  /// screen. A film opened from Downloads stays, like any other page.
  void _closeDownloads() {
    final route = _downloads;
    if (route == null || !route.isCurrent) return;
    _downloads = null;
    route.navigator?.removeRoute(route);
  }

  /// The phone Library tab: the last of Movies / TV Shows that was open.
  void selectLibrary() => select(
    _section == Section.movies || _section == Section.shows
        ? _section
        : _lastLibrary,
  );

  /// Another page says «open the library» and closes itself. On a TV the
  /// focus would go back to the old section of the menu, and the menu
  /// selects on focus: it goes to the library instead.
  void openLibrary() {
    selectLibrary();
    if (!KDensity.of(context).isTv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) menuFocus[_lastLibrary]?.requestFocus();
    });
  }

  void _onShowTwitch() {
    final s = _services!;
    final show = s.twitchVisible;
    final music = !s.profileControl.musicHidden;
    if (show == _showTwitch && music == _showMusic) return;
    final from = _section;
    setState(() {
      _showTwitch = show;
      _showMusic = music;
      if (!show && _section == Section.twitch) _section = Section.home;
      // The module went off (or the profile may not watch): no stream.
      if (!show) twitchMini.close();
      if (!music && _section == Section.music) _section = Section.home;
    });
    if (_section != from) _openBars();
  }

  void _onShowBooks() {
    final show = _services!.audiobooks.shown.value;
    if (show == _showBooks) return;
    final from = _section;
    setState(() {
      _showBooks = show;
      if (!show && _section == Section.audiobooks) _section = Section.home;
    });
    if (_section != from) _openBars();
  }

  /// The library [_watchMusic] listens to; only a TV asks.
  AppServices? _musicOf;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    final tv = KDensity.of(context).isTv;
    // Into the TV mode from a page that was there before it.
    if (tv && _wasTv == false) _focusOfMode();
    _wasTv = tv;
    if (tv && !identical(_musicOf, services)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || identical(_musicOf, services)) return;
        _musicOf = services;
        _watchMusic(services);
      });
    }
    if (!identical(services, _services)) {
      _services?.twitchShown.removeListener(_onShowTwitch);
      _services?.profileControl.removeListener(_onShowTwitch);
      _services?.profileControl.removeListener(_onLock);
      _services?.audiobooks.shown.removeListener(_onShowBooks);
      _services?.tvMode.personalTab.removeListener(_onPersonalTab);
      services.tvMode.personalTab.addListener(_onPersonalTab);
      services.audiobooks.shown.addListener(_onShowBooks);
      _showBooks = services.audiobooks.shown.value;
      // UI-076: «Аудиокниги» is in the menu from the first frame.
      unawaited(services.audiobooks.known.then((_) => partRead()));
      _services = services..twitchShown.addListener(_onShowTwitch);
      _musicOf = null;
      services.profileControl.addListener(_onShowTwitch);
      services.profileControl.addListener(_onLock);
      _showTwitch = services.twitchVisible;
      _showMusic = !services.profileControl.musicHidden;
      if (!_showTwitch && _section == Section.twitch) _section = Section.home;
      if (!_showMusic && _section == Section.music) _section = Section.home;
      // Books load after the first frame: a start in the section waits.
      if (!_showBooks &&
          _section == Section.audiobooks &&
          widget.initialSection != Section.audiobooks) {
        _section = Section.home;
      }
      _startTv(services);
      _startShare(services);
      _startLinks();
      OpenRecent.instance.follow(services.profileControl);
    }
  }

  /// PLAY-AND-009: Watch Next on Android TV; UI-022: `kinolune://` links on
  /// every Android device (the Watch Next row exists only on TVs).
  void _startTv(AppServices services) {
    _tv?.dispose();
    _tv = null;
    if (kIsWeb || !Platform.isAndroid) return;
    _tv = AndroidTvLauncher(
      services: services,
      onLink: (link) async => AppLinkQueue.instance.add(link),
    );
    _tv!.start().ignore();
  }

  /// UI-022: links and file arguments on the desktop — of the first start,
  /// of a second start (single instance) and URL opens on macOS.
  ///
  /// BUG-061: every link (Android's too) goes through [AppLinkQueue]; this
  /// shell takes them while it is on screen, and one that comes while it
  /// goes away waits for the next shell.
  void _startLinks() {
    AppLinkQueue.instance.attach(_takeLink);
    _links?.dispose();
    _links = null;
    if (!launchLinksPlatform) return;
    _links = LaunchLinks(
      onLink: (link) async => AppLinkQueue.instance.add(link),
      onTvMode: () => _services?.tvMode.enter(),
    );
    _links!.start().ignore();
  }

  Future<bool> _takeLink(AppLink link) => takeAppLink(this, link);

  /// BUG-267: a link that came under the App Lock pad opens after the PIN.
  void _onLock() {
    if (!_services!.profileControl.locked) {
      AppLinkQueue.instance.attach(_takeLink);
    }
  }

  /// UI-035, LIB-027: files shared to Kinolune go to the library (movies,
  /// shows, music, discs) or to «Личное» (photos, camera videos).
  void _startShare(AppServices services) {
    _share?.dispose();
    _share = null;
    if (kIsWeb || !Platform.isAndroid || services.filesControl == null) return;
    _share = ShareIntake(onShared: handleShared, onFailed: _shareFailed);
    _share!.start().ignore();
  }

  /// Files shared to Kinolune (copies in the app's cache, deleted after
  /// the upload): sorted by [addToLibrary]; a share of only photos and
  /// camera videos opens «Личное», where they land.
  Future<void> handleShared(List<String> paths) async {
    if (!mounted || paths.isEmpty) return;
    final shared = [for (final p in paths) UploadRequest(p, ownedCopy: true)];
    if (shared.every((r) => kindOfFile(r.name) == DropKind.personal) &&
        showPersonal) {
      select(Section.personal);
    }
    await addToLibrary(context, shared, onOpenDownloads: openDownloads);
  }

  void _shareFailed(int count) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const ValueKey('share-failed'),
          content: Text(context.l10n.filesShareFailed(count)),
        ),
      );
  }

  @override
  void initState() {
    super.initState();
    _current = this;
    if (_section == Section.shows) _lastLibrary = Section.shows;
    HardwareKeyboard.instance.addHandler(_searchKey);
    // Nested navigators grab focus for their first route; on TV the menu tab
    // must own the initial focus instead.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && KDensity.of(context).isTv) {
        menuFocus[tab]!.requestFocus();
      }
    });
  }

  /// The shell that speaks for [AppShell.chromeLeft] and
  /// [AppShell.chromeTop].
  static AppShellState? _current;

  /// Updates [AppShell.chromeLeft] and [AppShell.chromeTop] after this
  /// frame, when they changed.
  void _setChrome({double left = 0, double top = 0}) {
    if (AppShell.chromeLeft.value == left && AppShell.chromeTop.value == top) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      AppShell.chromeLeft.value = left;
      AppShell.chromeTop.value = top;
    });
  }

  @override
  void dispose() {
    _services?.twitchShown.removeListener(_onShowTwitch);
    _services?.profileControl.removeListener(_onShowTwitch);
    _services?.profileControl.removeListener(_onLock);
    _services?.audiobooks.shown.removeListener(_onShowBooks);
    _services?.tvMode.personalTab.removeListener(_onPersonalTab);
    _modeFocus?.cancel();
    unawaited(_musicSub?.cancel());
    _tv?.dispose();
    _share?.dispose();
    _links?.dispose();
    AppLinkQueue.instance.detach(_takeLink);
    inlineTitle.dispose();
    barsBack.dispose();
    barsOver.dispose();
    _titlePages.dispose();
    miniHeight.dispose();
    scanHeight.dispose();
    twitchMini.dispose();
    // What listens is told after the frame: the tree is locked now. The shell
    // of the next profile has said its own by then.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current != this) return;
      _current = null;
      AppShell.chromeLeft.value = 0;
      AppShell.chromeTop.value = 0;
    });
    AppMenuModel.instance.detach(this);
    HardwareKeyboard.instance.removeHandler(_searchKey);
    searchFocusRequests.dispose();
    _bleedHost.dispose();
    tvMini.dispose();
    for (final f in menuFocus.values) {
      f.dispose();
    }
    super.dispose();
  }

  Widget _rootFor(Section s) => switch (s) {
    Section.home => HomeScreen(
      onOpenSection: (i) => openSection(
        const [
          Section.home,
          Section.movies,
          Section.shows,
          Section.music,
          Section.audiobooks,
        ][i],
      ),
      // TWI-013: started Twitch VODs join the shared Continue row while the
      // section is shown.
      continueSources: () => [
        if (_services case final s?)
          s.twitch.continueEntries(enabled: s.twitchShown),
      ],
    ),
    Section.movies => const LibraryGridScreen(kind: ItemKind.movie),
    Section.shows => const LibraryGridScreen(kind: ItemKind.show),
    Section.twitch => const TwitchScreen(),
    Section.music => const MusicScreen(),
    Section.audiobooks => const AudiobooksScreen(),
    Section.personal => const PersonalScreen(),
    Section.search => const SearchScreen(),
    Section.settings => const SettingsScreen(),
  };

  /// The navigator of [s]; Settings and Search behind their locks
  /// (UI-015): a locked section builds none of its pages.
  Widget _sectionNavigator(Section s) {
    final nav = HeroControllerScope.none(
      child: Navigator(
        key: _navKeys[s],
        observers: [_observers[s]!, _popupWatch[s]!, _videoOpening[s]!],
        routeDirectionalTraversalEdgeBehavior:
            TraversalEdgeBehavior.parentScope,
        onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => switch (s) {
            // Their pictures run on under the bar.
            Section.home ||
            Section.movies ||
            Section.shows ||
            Section.twitch ||
            Section.search => _rootFor(s),
            _ => BelowBar(child: _rootFor(s)),
          },
        ),
      ),
    );
    return switch (s) {
      Section.settings => SectionLock(
        kind: LockKind.settings,
        onOpened: _enterOpened,
        child: nav,
      ),
      Section.search => SectionLock(
        kind: LockKind.search,
        onOpened: _enterOpened,
        child: nav,
      ),
      _ => nav,
    };
  }

  bool get _nestedCanPop => _navKeys[_section]!.currentState?.canPop() ?? false;

  /// BUG-287: the music (a book, a cast) over the page of the TV layout.
  final tvMini = FocusNode(
    debugLabel: 'tv-mini', // l10n-ignore
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// Where focus was before [tvMini].
  FocusNode? _beforeMini;

  KeyEventResult tvPageKey(FocusNode node, KeyEvent event) {
    final up = _tvUp(node, event);
    return up == KeyEventResult.ignored ? _tvDown(event) : up;
  }

  /// Down from the last line of the page goes to what plays over it: the
  /// menu goes to the page, not to it. A held arrow stops
  /// at the end of the page.
  KeyEventResult _tvDown(KeyEvent event) {
    final node = FocusManager.instance.primaryFocus;
    final ctx = node?.context;
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowDown ||
        node == null ||
        ctx == null ||
        !ctx.mounted ||
        ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    final scope = _tvPageScope(node);
    final below = scope?.traversalDescendants.any(
      (n) =>
          !identical(n, node) &&
          n is! FocusScopeNode &&
          (n.context?.mounted ?? false) &&
          !n.rect.isEmpty &&
          n.rect.bottom > node.rect.bottom &&
          n.rect.center.dy > node.rect.center.dy,
    );
    final mini = tvMini.traversalDescendants.firstOrNull;
    if (mini == null || (below ?? true)) return KeyEventResult.ignored;
    _beforeMini = node;
    mini.requestFocus();
    return KeyEventResult.handled;
  }

  /// Past the last button of the menu is what plays, too: the way there
  /// without going through a long page. False when nothing plays.
  bool enterTvMini() {
    final mini = tvMini.traversalDescendants.firstOrNull;
    if (mini == null) return false;
    _beforeMini = FocusManager.instance.primaryFocus;
    mini.requestFocus();
    return true;
  }

  /// A link opened a title over a page the remote had not been on yet: back
  /// on it nothing had the focus and «OK» did nothing (BUG-696).
  ///
  /// Not in the first frame: what the page left may still go from the list
  /// under it (a playlist that was deleted), and scrolling to a card then
  /// broke the tree of a screen reader.
  void _focusAfterPop([int frames = 2]) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (frames > 1) return _focusAfterPop(frames - 1);
        if (!mounted || !KDensity.of(context).isTv) return;
        final now = FocusManager.instance.primaryFocus;
        final page = _navKeys[_section]!.currentState?.focusNode;
        if (now is! FocusScopeNode ||
            now.focusedChild != null ||
            ![now, ...now.ancestors].contains(page)) {
          return;
        }
        TvFocus.firstIn(now)?.requestFocus();
      })
      ..scheduleFrame();
  }

  /// The focus goes from the top menu of a TV into the page of the section
  /// that is open, once it is built (DSN-064).
  void enterTvPage() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !KDensity.of(context).isTv) return;
      menuFocus[tab]!.focusInDirection(TraversalDirection.down);
    });
  }

  bool? _wasTv;
  Timer? _modeFocus;

  /// The pages that were open before the TV mode have had their `autofocus`.
  /// One that leaves the remote without a place to start from gets its first
  /// row lit, once the window and the curtain are still (BUG-762). What has
  /// the focus already keeps it, wherever it is.
  void _focusOfMode([int looks = 3]) {
    _modeFocus?.cancel();
    _modeFocus = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || !KDensity.of(context).isTv) return;
      final page = _observers[_section]!.top;
      final at = page is ModalRoute && page.isCurrent
          ? page.subtreeContext
          : null;
      final scope = at == null ? null : FocusScope.of(at);
      final now = FocusManager.instance.primaryFocus;
      // Nothing has it when it is on what the page stands in: its route, the
      // navigator, the window. A button, a panel over the page keep it.
      final nowhere =
          now == null ||
          !(now.context?.mounted ?? false) ||
          identical(now, scope) ||
          (scope?.ancestors.contains(now) ?? false);
      if (!nowhere) return;
      // Home reads what is in its first row, then the remote is on a card of
      // it (BUG-816).
      if (_section == Section.home) {
        if (looks > 1) return _focusOfMode(looks - 1);
        if (TvFirstRow.light case final light?) return light();
      }
      final first = scope == null ? null : TvFocus.firstIn(scope);
      if (first != null) return first.requestFocus();
      if (looks > 1) _focusOfMode(looks - 1);
    });
  }

  /// Into a section that the PIN has just opened (BUG-740): its pages are
  /// built only now, in a frame or two.
  void _enterOpened([int frames = 4]) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || !KDensity.of(context).isTv) return;
        final page = _observers[_section]!.top;
        final at = page is ModalRoute ? page.subtreeContext : null;
        final first = at == null ? null : TvFocus.firstIn(FocusScope.of(at));
        // The page takes the focus for itself once more as it opens.
        if (first != null && !first.hasPrimaryFocus) first.requestFocus();
        if (frames > 1) _enterOpened(frames - 1);
      })
      ..scheduleFrame();
  }

  /// Up from what plays returns to where it was entered from.
  KeyEventResult tvMiniKey(FocusNode _, KeyEvent event) {
    final before = _beforeMini;
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowUp ||
        before == null ||
        !(before.context?.mounted ?? false) ||
        !before.canRequestFocus) {
      return KeyEventResult.ignored;
    }
    _beforeMini = null;
    before.requestFocus();
    return KeyEventResult.handled;
  }

  /// The page's route: the scope right under the section's navigator (whose
  /// own node is not a scope: TV-002, it was never found). The PIN of a
  /// closed section stands in place of the navigator (BUG-740).
  FocusNode? _tvPageScope(FocusNode node) {
    final ctx = node.context;
    final gate = ctx == null || !ctx.mounted ? null : SectionLock.scopeOf(ctx);
    if (gate != null) return gate;
    final nav = _navKeys[_section]!.currentState?.focusNode;
    for (final n in [node, ...node.ancestors]) {
      if (identical(n.parent, nav)) return n;
    }
    return null;
  }

  /// UI-060: on TV, Up from the top row of a page goes to the section's
  /// tab in the top menu (tvOS tab bar) and shows the page from its top.
  /// Anything focusable above keeps Up inside the page (a row above is
  /// always built: lists build ahead of the visible part).
  KeyEventResult _tvUp(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent || event.logicalKey != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final node = FocusManager.instance.primaryFocus;
    final ctx = node?.context;
    if (node == null || ctx == null || !ctx.mounted) {
      return KeyEventResult.ignored;
    }
    final scope = _tvPageScope(node);
    final top = node.rect.top;
    // TV-002: what is laid out and shown, not a scope or an element of
    // nothing (a page's own scope, a hidden field).
    final above = scope?.traversalDescendants.any(
      (n) =>
          !identical(n, node) &&
          n is! FocusScopeNode &&
          (n.context?.mounted ?? false) &&
          !n.rect.isEmpty &&
          n.rect.bottom <= top,
    );
    if (above ?? true) return KeyEventResult.ignored;
    for (
      var list = Scrollable.maybeOf(ctx);
      list != null;
      list = Scrollable.maybeOf(list.context)
    ) {
      final p = list.position;
      if (p.axis == Axis.vertical &&
          p.hasContentDimensions &&
          p.pixels > p.minScrollExtent) {
        if (PaMotion.of(context).reduceMotion) {
          p.jumpTo(p.minScrollExtent);
          continue;
        }
        unawaited(
          p.animateTo(
            p.minScrollExtent,
            duration: KMotion.focus,
            curve: Curves.easeOutCubic,
          ),
        );
      }
    }
    menuFocus[tab]!.requestFocus();
    return KeyEventResult.handled;
  }

  /// Back, as Esc does (the macOS View menu, UI-022).
  void back() => _handleBack();

  void _handleBack() {
    // UI-065: every step back of the shell (a row, a page, the menu).
    UiSounds.play(UiSound.back);
    // UI-076: Back takes back a press on «Смотреть» that still waits.
    if (VideoOpening.drop()) return;
    final d = KDensity.of(context);
    // TV-002: in a row away from its start, Back first goes to the start
    // (not in the top menu, whose sections are a row too).
    if (d.isTv &&
        !menuFocus.values.any((n) => n.hasPrimaryFocus) &&
        TvFocus.backToRowStart()) {
      return;
    }
    final nav = _navKeys[_section]!.currentState;
    if (nav != null && nav.canPop()) {
      // The page has its say: one with unsaved changes asks first
      // (BUG-336), one with folders goes a folder up (BUG-461).
      nav.maybePop().ignore();
      return;
    }
    if (d.isTv && !menuFocus[tab]!.hasFocus) {
      menuFocus[tab]!.requestFocus();
      return;
    }
    if (_section != Section.home) {
      setState(() => _section = Section.home);
      _openBars();
      if (d.isTv) menuFocus[Section.home]!.requestFocus();
      return;
    }
    // DSN-064: the last step of «Back» on a computer asks how to get out; on
    // a TV box it leaves to the system.
    if (Services.read(context).tvMode.on) {
      toggleTvQuickMenu(TvRoot.maybeOf(context));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final size = WindowSize.of(context);
    final layout = NavLayout.resolve(FormFactorScope.of(context), size);
    // UI-022: the macOS menu bar acts on this shell and its sections.
    final sections = menuSections;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppMenuModel.instance.attach(this, sections);
    });

    final stack = IndexedStack(
      index: _section.index,
      children: [
        for (final s in Section.values)
          SectionActive(
            active: s == _section,
            // BUG-270: an IndexedStack leaves the tickers of its hidden
            // children on, and a page takes them for "I am on screen": its
            // trailer went on playing behind the other section.
            child: TickerMode(
              enabled: s == _section,
              // BUG-015: an inactive section is out of the semantics tree.
              child: HiddenSemantics(
                hidden: s != _section,
                child: _sectionNavigator(s),
              ),
            ),
          ),
      ],
    );
    // UI-021: the pages get their own semantics container. A route's modal
    // barrier blocks the semantics of everything painted before it in the
    // same container, which hid the sidebar and the rail from TalkBack,
    // VoiceOver, Narrator and Orca.
    final content = Semantics(
      container: true,
      child: NavLayoutScope(
        layout: layout,
        // TWI-051: the mini window keeps clear of the music bar.
        child: TwitchMiniPlayerHost(
          controller: twitchMini,
          padding: const EdgeInsets.only(bottom: 76),
          child: BarsStepBack(back: barsBack, scrolled: barsOver, child: stack),
        ),
      ),
    );

    // Asked again whenever the focus of a TV comes to the menu or leaves it:
    // with the shell alone «Back» left the app from a card, or not at all
    // from the menu (BUG-668).
    bool canExit() =>
        _section == Section.home &&
        !_nestedCanPop &&
        !(d.isTv && !menuFocus[Section.home]!.hasFocus);
    // DSN-053: a wide window keeps its sections in the bar at the top, or in
    // the sidebar (DSN-035) when the user asked for it.
    final Widget body = ValueListenableBuilder<bool>(
      valueListenable: Services.of(context).navSidebar,
      builder: (context, inSidebar, _) {
        final sidebar = layout == NavLayout.sidebar && inSidebar;
        // The sidebar reports its own edge: it can shrink to icons.
        if (!sidebar) {
          final bar = layout == NavLayout.sidebar || layout == NavLayout.rail;
          _setChrome(top: bar ? _BarLayout._top + GlassNavBar.heightOf(d) : 0);
        }
        return switch (layout) {
          NavLayout.topMenu => TvLayout(shell: this, content: content),
          NavLayout.sidebar when sidebar => _SidebarLayout(
            shell: this,
            content: content,
            width: size == WindowSize.large ? 220 : 204,
          ),
          NavLayout.sidebar ||
          NavLayout.rail => _BarLayout(shell: this, content: content),
          NavLayout.tabs => _PhoneLayout(shell: this, content: content),
        };
      },
    );
    return ListenableBuilder(
      listenable: Listenable.merge([
        VideoOpening.waits,
        if (d.isTv) menuFocus[Section.home],
      ]),
      builder: (context, page) => PopScope(
        canPop: canExit() && !VideoOpening.waits.value,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleBack();
        },
        child: page!,
      ),
      child: Shortcuts(
        shortcuts: const {
          // One step a press, however long it is held (BUG-257).
          SingleActivator(LogicalKeyboardKey.escape, includeRepeats: false):
              _BackIntent(),
          // TV-002: gamepad B is Back, as on Android TV.
          SingleActivator(
            LogicalKeyboardKey.gameButtonB,
            includeRepeats: false,
          ): _BackIntent(),
        },
        child: Actions(
          actions: {
            _BackIntent: CallbackAction<_BackIntent>(
              onInvoke: (_) => _handleBack(),
            ),
          },
          // LIB-027: files and folders dragged onto the window go to the
          // library (desktop only; elsewhere it is just the body).
          child: LibraryDropZone(
            onOpenDownloads: openDownloads,
            // BUG-015: under the fullscreen player the shell is out of the
            // semantics tree (its route is offstage, tickers off).
            child: HiddenSemantics(
              hidden: false,
              // DIST-036: «a Kinolune OS update is out», top right.
              child: OsUpdateNoticeHost(child: AppMenuCover(child: body)),
            ),
          ),
        ),
      ),
    );
  }

  /// UI-045: Ctrl+K (Cmd+K on macOS) or «/» opens Search from anywhere in
  /// the shell, also with nothing focused; «/» typed into a text field
  /// stays there. Not over the player, a dialog or a lock screen.
  bool _searchKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final kb = HardwareKeyboard.instance;
    final k =
        event.logicalKey == LogicalKeyboardKey.keyK &&
        (kb.isControlPressed || kb.isMetaPressed) &&
        !kb.isAltPressed &&
        !kb.isShiftPressed;
    final slash =
        event.character == '/' &&
        !kb.isControlPressed &&
        !kb.isMetaPressed &&
        !kb.isAltPressed &&
        !_typing();
    if (!k && !slash) return false;
    openSearch();
    return true;
  }

  static bool _typing() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }
}

class _BackIntent extends Intent {
  const _BackIntent();
}

class _RebuildObserver extends NavigatorObserver {
  _RebuildObserver(this.onChange, this.onPop);
  final VoidCallback onChange;
  final VoidCallback onPop;

  /// The route on top of the section.
  Route<dynamic>? top;

  void _later(Route<dynamic>? now) {
    top = now;
    WidgetsBinding.instance.addPostFrameCallback((_) => onChange());
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _later(route);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _later(previousRoute);
    onPop();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _later(top == null || top == oldRoute ? newRoute : top);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _later(top == route ? previousRoute : top);
}

/// Mini player docked over the content when music is queued, or a book is
/// open (MUS-018): the one that played last. MUS-005: a capsule above the
/// tabs on a phone, a bar along the bottom on the desktop, a plate on TV.
/// The video player covers it (a fullscreen route on the root navigator).
class ShellMiniPlayer extends StatelessWidget {
  const ShellMiniPlayer({
    super.key,
    this.maxWidth = 560,
    this.style = MiniPlayerStyle.capsule,
    this.above = 0,
  });

  /// Space over it, while it is there.
  final double above;
  final double maxWidth;
  final MiniPlayerStyle style;

  /// DSN-030: the mini player on the app's glass; on a TV its edge is quiet
  /// until the remote comes to it.
  Widget _glass(Widget child, BorderRadius radius) => PaGlass(
    level: PaGlassLevel.regular,
    edge: style == MiniPlayerStyle.tv ? .6 : 1,
    borderRadius: radius,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final books = services.audiobooks;
    // PLAY-012: the cast mini-controller sits above the music bar.
    final cast = CastController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        services.music,
        books,
        cast,
        services.remote,
      ]),
      builder: (context, _) {
        final book =
            books.player.book != null &&
            (services.music.current == null || books.bookIsLatest);
        // DSN-064: on a TV the music lives in the top bar.
        final music =
            style != MiniPlayerStyle.tv &&
            (services.music.current != null || book);
        final casting = cast.offered && cast.session != null;
        // UI-050: what plays on the TV, with the phone as its remote.
        final remote = FormFactorScope.of(context) == FormFactor.phone
            ? services.remote.shown
            : const <RemotePlayer>[];
        if (!music && !casting && remote.isEmpty) {
          return const SizedBox.shrink();
        }
        Widget docked(Widget child, {double? radius}) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(
                // A capsule in every size (DSN-054).
                radius ?? 36,
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x80000000),
                  blurRadius: 24,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: child,
          ),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: above),
            if (casting)
              docked(CastMiniBar(controller: cast), radius: CastMiniBar.radius),
            if (casting && (music || remote.isNotEmpty))
              const SizedBox(height: 8),
            for (final (i, p) in remote.indexed) ...[
              docked(
                RemoteMiniBar(remote: services.remote, player: p),
                radius: RemoteMiniBar.radius,
              ),
              if (music || i < remote.length - 1) const SizedBox(height: 8),
            ],
            if (music)
              docked(
                book
                    ? BookMiniBar(style: style, surface: _glass)
                    : NowPlayingBar(
                        controller: services.music,
                        style: style,
                        onOpen: (cover, body) =>
                            openNowPlaying(context, cover: cover, body: body),
                        surface: _glass,
                      ),
              ),
          ],
        );
      },
    );
  }
}

/// System insets (edge to edge on Android, the notch on iOS). The shell
/// does not pad its pages: their headers start below the status bar
/// ([KDensity.safeTop], used by `PageTitle` and the Home hero) while
/// backdrops run under it. This scrim keeps the clock and the status icons
/// legible over content scrolled beneath them. Without a top inset (desktop,
/// TV) it draws nothing.
class _StatusBarScrim extends StatelessWidget {
  const _StatusBarScrim();

  /// How far below the status bar the scrim fades out.
  static const _fade = 24.0;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    // Always positioned: a non-positioned child would size the Stack.
    return Positioned(
      left: 0,
      top: 0,
      right: 0,
      height: top <= 0 ? 0 : top + _fade,
      child: top <= 0
          ? const SizedBox.shrink()
          : IgnorePointer(
              // BUG-122: the scrim melts into the art below the status bar;
              // a flat strip left a hard seam across the hero.
              child: DecoratedBox(
                key: const ValueKey('status-bar-scrim'),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      KColors.bgBase.withValues(alpha: .72),
                      KColors.bgBase.withValues(alpha: .6),
                      KColors.bgBase.withValues(alpha: 0),
                    ],
                    stops: [0, .6 * top / (top + _fade), 1],
                  ),
                ),
              ),
            ),
    );
  }
}

// ---------------------------------------------------------------- tablet

/// Library scan progress at the bottom of the sidebar and the rail.
/// «Downloads» in the sidebar, the rail and on the phone's Home (UI-018):
/// shown while there are downloads or copies, with the progress of the
/// queue from the core's events; opens the Downloads screen. The TV opens
/// it from Settings.
class _DownloadsEntry extends StatelessWidget {
  const _DownloadsEntry({
    required this.shell,
    this.compact = false,
    this.phone = false,
  });

  final AppShellState shell;
  final bool compact;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final offline = Services.of(context).offline;
    if (offline == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: offline,
      builder: (context, _) => _build(context, offline),
    );
  }

  Widget _build(BuildContext context, OfflineController offline) {
    if (offline.visible.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final active = offline.activeCount;
    final progress = offline.activeProgress;
    final title = context.l10n.offlineScreenTitle;
    final subtitle = _downloadsLine(context, offline);
    final glyph = Icon(
      active > 0 ? Icons.downloading_rounded : Icons.download_done_rounded,
      size: compact || phone ? 22 : 17,
      color: active > 0 ? KColors.accentSoft : KColors.textSecondary,
    );
    final icon = active > 0
        ? Badge(
            label: Text('$active'),
            backgroundColor: KColors.accent,
            child: glyph,
          )
        : glyph;
    if (phone) {
      return IconButton(
        key: const ValueKey('nav-downloads'),
        tooltip: '$title · $subtitle',
        onPressed: shell.openDownloads,
        // BUG-628: the number on the sign is not the name of the button.
        icon: ExcludeSemantics(child: icon),
      );
    }
    if (compact) {
      return Tooltip(
        message: '$title · $subtitle',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: KFocusable(
            key: const ValueKey('nav-downloads'),
            onActivate: shell.openDownloads,
            focusScale: 1.0,
            light: false,
            radius: 12,
            semanticLabel: '$title, $subtitle',
            builder: (context, hovered) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: [
                  icon,
                  if (active > 0) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      width: 40,
                      child: LinearProgressIndicator(value: progress),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }
    // The compact sidebar row (DSN-035).
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: KFocusable(
        key: const ValueKey('nav-downloads'),
        onActivate: shell.openDownloads,
        focusScale: 1.0,
        light: false,
        radius: 8,
        semanticLabel: '$title, $subtitle',
        builder: (context, hovered) => AnimatedContainer(
          duration: KMotion.focus,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: hovered ? KColors.overlay(.06) : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              icon,
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 13,
                        color: KColors.textPrimary,
                      ),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                    if (active > 0) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(value: progress),
                    ],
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

/// How many are on their way and how far, or how many are saved.
String _downloadsLine(BuildContext context, OfflineController offline) {
  final l = context.l10n;
  final active = offline.activeCount;
  if (active == 0) return l.downloadsNavCopies(offline.copies.length);
  return [
    l.offlineSettingsOpenCount(active),
    if (offline.activeProgress case final p?)
      formatOfflinePercent(Localizations.localeOf(context), p),
  ].join(' · ');
}

/// «Downloads» in the floating bar (DSN-053): a sign among the tools, with
/// the progress round it. A plate in the corner covered the end of every
/// page for as long as one film was saved.
class _DownloadsSign extends StatelessWidget {
  const _DownloadsSign({required this.offline});

  final OfflineController offline;

  @override
  Widget build(BuildContext context) {
    final color = KColors.textPrimary;
    if (offline.activeCount == 0) {
      return Icon(CupertinoIcons.arrow_down_circle, size: 20, color: color);
    }
    return SizedBox.square(
      dimension: 22,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: CircularProgressIndicator(
              value: offline.activeProgress ?? 0,
              strokeWidth: 2,
              color: color,
              backgroundColor: color.withValues(alpha: .28),
            ),
          ),
          Icon(CupertinoIcons.arrow_down, size: 12, color: color),
        ],
      ),
    );
  }
}

class _ScanProgress extends StatelessWidget {
  const _ScanProgress({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    if (!services.scanning) return const SizedBox.shrink();
    final p =
        services.scanProgress ??
        const ScanProgress(phase: ScanPhase.connecting);
    if (compact) {
      // LIB-023: the rail shows the bar; the tooltip says what runs.
      return Tooltip(
        message: scanStatusText(context.l10n, p),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: LinearProgressIndicator(value: scanFraction(p)),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.shellScanningLibrary,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: KColors.textCaption,
            ),
          ),
          const SizedBox(height: 8),
          ScanStatusView(progress: p, dense: true),
        ],
      ),
    );
  }
}

/// A row of the glass panel (first) and the page (second) that draws the
/// page first and the panel over it (DSN-040): the page's art runs on
/// under the glass. Taps reach the panel first. The children keep their
/// order, so focus and screen readers go through the panel first as
/// before.
class _PanelRow extends Row {
  const _PanelRow({required super.children});

  @override
  RenderFlex createRenderObject(BuildContext context) => _RenderPanelRow(
    direction: direction,
    mainAxisAlignment: mainAxisAlignment,
    mainAxisSize: mainAxisSize,
    crossAxisAlignment: crossAxisAlignment,
    textDirection: getEffectiveTextDirection(context),
    verticalDirection: verticalDirection,
    textBaseline: textBaseline,
    clipBehavior: clipBehavior,
    spacing: spacing,
  );
}

class _RenderPanelRow extends RenderFlex {
  _RenderPanelRow({
    super.direction,
    super.mainAxisAlignment,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
    super.verticalDirection,
    super.textBaseline,
    super.clipBehavior,
    super.spacing,
  });

  @override
  void defaultPaint(PaintingContext context, Offset offset) {
    var child = lastChild;
    while (child != null) {
      final data = child.parentData! as FlexParentData;
      context.paintChild(child, data.offset + offset);
      child = data.previousSibling;
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    var child = firstChild;
    while (child != null) {
      final data = child.parentData! as FlexParentData;
      final hit = result.addWithPaintOffset(
        offset: data.offset,
        position: position,
        hitTest: (result, transformed) =>
            child!.hitTest(result, position: transformed),
      );
      if (hit) return true;
      child = data.nextSibling;
    }
    return false;
  }
}

/// Groups of the sidebar (DSN-035), as in the macOS and iPadOS sidebars:
/// Home alone on top, the media under a small grey «Медиатека» header,
/// Twitch under «Онлайн», then Search and Settings after a gap.
enum _SidebarGroup { top, library, online, tools }

_SidebarGroup _groupOf(Section s) => switch (s) {
  Section.home => _SidebarGroup.top,
  Section.movies ||
  Section.shows ||
  Section.music ||
  Section.audiobooks ||
  Section.personal => _SidebarGroup.library,
  Section.twitch => _SidebarGroup.online,
  Section.search || Section.settings => _SidebarGroup.tools,
};

/// Expanded and large windows (tablet in landscape, desktop): a compact
/// Apple-like sidebar (DSN-035) — narrow (~210 px), rows of ~30 px with
/// small accent-tinted icons and 13 px text, small grey section headers,
/// the selected row on a rounded fill hugging the row. The button at the
/// top shrinks it to icons (remembered on the device). Tablets keep the
/// same look with taller rows for fingers.
class _SidebarLayout extends StatelessWidget {
  const _SidebarLayout({
    required this.shell,
    required this.content,
    this.width = 212,
  });

  /// Width of the sidebar shrunk to icons.
  static const collapsedWidth = 60.0;

  /// Below this width the panel draws its icon-only content (also while
  /// it animates between the two).
  static const _iconOnlyBelow = 150.0;

  final AppShellState shell;
  final Widget content;
  final double width;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final motion = PaMotion.of(context);
    final collapsed = Services.of(context).sidebarCollapsed;
    return Scaffold(
      key: const ValueKey('nav-sidebar'),
      floatingActionButtonLocation: MiniPlayerSpace.location,
      floatingActionButton: MiniPlayerSpace(height: shell.miniHeight, gap: 20),
      // DSN-040: the page is drawn under the panel (see [_PanelRow]).
      body: _PanelRow(
        children: [
          // A floating glass panel over the page background (DSN-030).
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 0, 10),
            child: ValueListenableBuilder<bool>(
              valueListenable: collapsed,
              builder: (context, isCollapsed, _) {
                shell._setChrome(
                  left: 10 + (isCollapsed ? collapsedWidth : width),
                );
                return AnimatedContainer(
                  duration: motion.normal,
                  curve: motion.standard,
                  width: isCollapsed ? collapsedWidth : width,
                  child: PaGlass(
                    level: PaGlassLevel.thin,
                    borderRadius: BorderRadius.circular(d.panelRadius),
                    child: SafeArea(
                      right: false,
                      child: ClipRect(
                        child: LayoutBuilder(
                          builder: (context, box) => _SidebarPanel(
                            shell: shell,
                            iconOnly:
                                isCollapsed || box.maxWidth < _iconOnlyBelow,
                            collapsed: isCollapsed,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Expanded(
            // The strip under the panel follows its width, also when it
            // shrinks to icons (DSN-035).
            child: ValueListenableBuilder<bool>(
              valueListenable: collapsed,
              builder: (context, isCollapsed, _) {
                final start = 10 + (isCollapsed ? collapsedWidth : width);
                return ShellBleed(
                  start: start,
                  host: shell._bleedHost,
                  child: Stack(
                    // The heroes' art under the panel lies past the page.
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: ClearOfMiniPlayer(
                          height: shell.miniHeight,
                          gap: 20,
                          child: content,
                        ),
                      ),
                      ShellBleedLayer(host: shell._bleedHost, start: start),
                      const _StatusBarScrim(),
                      // DIST-032: Wi-Fi and network, top right of Home.
                      if (shell.section == Section.home && !shell._nestedCanPop)
                        Positioned(
                          right: 20,
                          top: MediaQuery.paddingOf(context).top + 14,
                          child: SystemStatusButtons(
                            network: NetworkStatusButton(),
                          ),
                        ),
                      Positioned(
                        left: 24,
                        right: 24,
                        bottom: 20,
                        child: Center(
                          child: PlayerBarHeight(
                            height: shell.miniHeight,
                            child: const ShellMiniPlayer(
                              maxWidth: 1040,
                              style: MiniPlayerStyle.bar,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// The content of the sidebar: the logo with the collapse button, the
/// grouped sections, Downloads and the scan progress at the bottom.
class _SidebarPanel extends StatelessWidget {
  const _SidebarPanel({
    required this.shell,
    required this.iconOnly,
    required this.collapsed,
  });

  final AppShellState shell;
  final bool iconOnly;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final touch = !KDensity.of(context).isDesktop;
    final items = <Widget>[];
    _SidebarGroup? group;
    // By group, in the menu order within each: Streams sit between Shows
    // and Music in the menu, which split «Медиатека» in two.
    final sections = [
      for (final g in _SidebarGroup.values)
        ...shell.menuSections.where((s) => _groupOf(s) == g),
    ];
    for (final s in sections) {
      final g = _groupOf(s);
      if (g != group && group != null) {
        final header = switch (g) {
          _SidebarGroup.library => l.navSectionLibrary,
          _SidebarGroup.online => l.navSectionOnline,
          _ => null,
        };
        items.add(
          iconOnly || header == null
              ? SizedBox(height: header == null ? 14 : 10)
              : _SidebarHeader(label: header),
        );
      }
      group = g;
      items.add(
        _SidebarItem(
          section: s,
          selected: shell.section == s,
          iconOnly: iconOnly,
          touch: touch,
          onTap: () => shell.select(s),
        ),
      );
    }
    return FocusTraversalGroup(
      key: const ValueKey('nav-sidebar-panel'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SidebarTop(iconOnly: iconOnly, collapsed: collapsed),
          Expanded(
            // Not the primary scroll view: on iOS and Android the status
            // bar tap and PrimaryScrollController belong to the page.
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: items,
              ),
            ),
          ),
          _DownloadsEntry(shell: shell, compact: iconOnly),
          _ScanProgress(compact: iconOnly),
          TvModeRow(compact: iconOnly),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}

/// The small logo and the button that shrinks the sidebar to icons and
/// back; shrunk, the button sits under the logo mark.
class _SidebarTop extends StatelessWidget {
  const _SidebarTop({required this.iconOnly, required this.collapsed});

  final bool iconOnly;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final toggle = IconButton(
      key: const ValueKey('nav-sidebar-toggle'),
      tooltip: collapsed ? l.navSidebarExpand : l.navSidebarCollapse,
      iconSize: 17,
      visualDensity: VisualDensity.compact,
      color: KColors.textSecondary,
      onPressed: () => services.setSidebarCollapsed(!collapsed),
      icon: Icon(
        collapsed ? Icons.view_sidebar_outlined : Icons.view_sidebar_rounded,
      ),
    );
    if (iconOnly) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
        child: Column(
          children: [
            const KinoluneLogo(size: 22, showName: false),
            const SizedBox(height: 6),
            toggle,
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 6, 10),
      child: Row(
        children: [
          // All the width the toggle leaves: the wordmark shrinks only when
          // the panel is really too narrow (large text scale).
          const Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: KinoluneLogo(size: 20),
              ),
            ),
          ),
          toggle,
        ],
      ),
    );
  }
}

/// A small grey section header («Медиатека», «Онлайн»): 11 px, so it takes
/// [KColors.textCaption] — the tertiary grey falls under WCAG AA on the
/// glass (a11y_test).
class _SidebarHeader extends StatelessWidget {
  const _SidebarHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 12, 4),
      child: Semantics(
        header: true,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: .2,
            color: KColors.textCaption,
          ),
        ),
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.section,
    required this.selected,
    required this.onTap,
    this.iconOnly = false,
    this.touch = false,
  });

  final Section section;
  final bool selected;
  final VoidCallback onTap;

  /// Only the icon, with the name in a tooltip (the shrunk sidebar).
  final bool iconOnly;

  /// Taller rows for fingers (tablets).
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = section.label(context.l10n);
    final icon = Icon(
      selected ? section.selectedIcon : section.icon,
      size: 17,
      color: KColors.accentSoft,
    );
    final item = KFocusable(
      onActivate: onTap,
      focusScale: 1.0,
      light: false,
      radius: 8,
      semanticLabel: label,
      selected: selected,
      // The selected row on a subtle rounded fill hugging the row.
      builder: (context, hovered) => AnimatedContainer(
        duration: KMotion.focus,
        constraints: BoxConstraints(minHeight: touch ? 40 : 30),
        padding: EdgeInsets.symmetric(horizontal: iconOnly ? 0 : 8),
        decoration: BoxDecoration(
          color: selected
              ? KColors.overlay(.12)
              : hovered
              ? KColors.overlay(.06)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        alignment: iconOnly
            ? Alignment.center
            : AlignmentDirectional.centerStart,
        child: iconOnly
            ? icon
            : Row(
                children: [
                  icon,
                  const SizedBox(width: 9),
                  // The item is already named: screen readers said
                  // «Главная, Главная» (QA-009). A long label ellipsizes
                  // instead of running past the sidebar.
                  Expanded(
                    child: ExcludeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 13,
                            height: 1.25,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: KColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      // The row already carries the label in its semantics: a tooltip node
      // would make screen readers say the name twice (QA-009).
      child: iconOnly
          ? Tooltip(message: label, excludeFromSemantics: true, child: item)
          : item,
    );
  }
}

// ------------------------------------------------- desktop and tablet: the bar

/// A computer and a tablet (DSN-053): the page runs edge to edge and the
/// navigation floats over it as drops of glass ([GlassNavBar]); the logo
/// stands on the left, search, settings (the profile on a tablet) and
/// «Режим ТВ» on the right, a running scan in the corner below.
class _BarLayout extends StatelessWidget {
  const _BarLayout({required this.shell, required this.content});

  final AppShellState shell;
  final Widget content;

  static const _top = 14.0;

  /// Narrower than this the logo gives its place to the sections.
  static const _logoFrom = 900.0;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final media = MediaQuery.of(context);
    final services = Services.of(context);
    final tv = services.tvMode;
    final offline = services.offline;
    final touch = !d.isDesktop;
    final tabs = [
      for (final s in shell.menuSections)
        if (s != Section.search && s != Section.settings) s,
    ];
    final tools = [Section.search, Section.settings];
    final at = tabs.indexOf(shell.section);
    final tool = tools.indexOf(shell.section);
    GlassNavItem item(Section s, {Widget? sign, String? label}) => GlassNavItem(
      key: ValueKey('nav-${s.name}'),
      icon: barIcon(s),
      label: label ?? s.label(l),
      sign: sign,
      onTap: () {
        if (touch && s != shell.section) Haptics.play(HapticEvent.pageChange);
        shell.select(s);
      },
    );
    final bar = GlassNavBar.heightOf(d);
    final top = media.padding.top;
    // UI-080: a half-open iPhone Duo folds along the middle of the bar. The
    // sections keep left of the fold, the tools and the mini player right of
    // it.
    final divide = switch (PaFold.of(context)) {
      final f? when !f.horizontal => f,
      _ => null,
    };
    final logo = divide == null && media.size.width >= _logoFrom;
    return Scaffold(
      key: const ValueKey('nav-desktop'),
      floatingActionButtonLocation: MiniPlayerSpace.location,
      floatingActionButton: MiniPlayerSpace(
        height: shell.miniHeight,
        gap: 20 + media.padding.bottom,
      ),
      body: Stack(
        children: [
          Positioned.fill(
            // Headers start below the bar, pictures run under it.
            // Their end stands clear of the plate of a scan.
            child: ValueListenableBuilder<double?>(
              valueListenable: shell.scanHeight,
              builder: (context, scan, child) => MediaQuery(
                data: media.copyWith(
                  padding: media.padding.copyWith(
                    top: top + _top + bar,
                    bottom: media.padding.bottom + (scan ?? 0),
                  ),
                ),
                child: child!,
              ),
              child: ClearOfMiniPlayer(
                height: shell.miniHeight,
                // It counts the plate of a scan too, which is in the padding.
                plate: shell.scanHeight,
                gap: 20,
                child: BarBack(pages: shell._titlePages, child: content),
              ),
            ),
          ),
          const _StatusBarScrim(),
          BarShade(over: shell.barsOver, height: top + _top + bar + 44),
          if (logo)
            Positioned(
              left: d.pageInsets.left,
              top: top + _top,
              height: bar,
              // A page opened from another has «Back» in this place.
              child: _StepAside(
                away: shell._nestedCanPop,
                child: const Center(
                  child: KinoluneLogo(size: 22, onPicture: true),
                ),
              ),
            ),
          Positioned(
            left: d.pageInsets.left,
            right: d.pageInsets.right,
            top: top + _top,
            child: FocusTraversalGroup(
              // A page may ask for «Back» while it is on screen: the window
              // was made wider, the phone was turned.
              child: ListenableBuilder(
                listenable: Listenable.merge([shell._titlePages, offline]),
                builder: (context, _) {
                  final downloads =
                      offline != null && offline.visible.isNotEmpty;
                  return Stack(
                    children: [
                      GlassNavBar(
                        key: const ValueKey('nav-desktop-bar'),
                        back: shell.barsBack,
                        lead: logo ? 150 : (shell._titleOpen ? bar : 0),
                        tabsEnd: divide == null
                            ? null
                            : divide.bounds.left - d.pageInsets.left,
                        tabs: [for (final s in tabs) item(s)],
                        tools: [
                          if (downloads)
                            GlassNavItem(
                              key: const ValueKey('nav-downloads'),
                              icon: CupertinoIcons.arrow_down_circle,
                              sign: _DownloadsSign(offline: offline),
                              label:
                                  '${l.offlineScreenTitle}, '
                                  '${_downloadsLine(context, offline)}',
                              onTap: shell.openDownloads,
                            ),
                          item(Section.search),
                          touch
                              ? item(
                                  Section.settings,
                                  label: l.navProfile,
                                  sign: _ProfileSign(
                                    size: bar - 22,
                                    onGlass: true,
                                  ),
                                )
                              : item(Section.settings),
                          if (tv.supported)
                            GlassNavItem(
                              key: const ValueKey('nav-tv-mode'),
                              icon: Icons.tv_rounded,
                              label: l.tvModeTitle,
                              onTap: tv.toggle,
                            ),
                        ],
                        selectedTab: at < 0 ? null : at,
                        selectedTool: tool < 0
                            ? null
                            : tool + (downloads ? 1 : 0),
                      ),
                      if (shell._titleOpen)
                        GlassBackButton(
                          size: bar,
                          tooltip: l.commonBack,
                          onPressed: () => shell
                              ._navKeys[shell._section]!
                              .currentState
                              ?.maybePop()
                              .ignore(),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
          // DIST-032: Wi-Fi and network under the tools of Home.
          if (shell.section == Section.home && !shell._nestedCanPop)
            Positioned(
              right: d.pageInsets.right,
              top: top + _top + bar + 10,
              child: SystemStatusButtons(network: NetworkStatusButton()),
            ),
          Positioned(
            left: 24 + (divide?.second.left ?? media.padding.left),
            right: 24 + media.padding.right,
            bottom: 20 + media.padding.bottom,
            // Messages stand over all of it (BUG-292).
            child: PlayerBarHeight(
              height: shell.miniHeight,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // A running scan, quietly in the corner, over the mini
                  // player when both are there.
                  Align(
                    alignment: Alignment.centerRight,
                    heightFactor: 1,
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: math.max(
                          d.pageInsets.right - media.padding.right - 24,
                          0,
                        ),
                      ),
                      child: SizedBox(
                        width: 236,
                        child: PlayerBarHeight(
                          height: shell.scanHeight,
                          child: const _ScanPlate(),
                        ),
                      ),
                    ),
                  ),
                  const ShellMiniPlayer(
                    maxWidth: 1040,
                    style: MiniPlayerStyle.bar,
                    above: 12,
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

/// The picture of the active profile (UI-015), or a plain sign.
class _ProfileSign extends StatelessWidget {
  const _ProfileSign({required this.size, this.onGlass = false});

  final double size;

  /// On the glass of the bar: a sign as its neighbours, no disc under it.
  final bool onGlass;

  @override
  Widget build(BuildContext context) =>
      switch (Services.of(context).profileControl.active) {
        final p? => ProfileAvatar.of(p, size: size),
        null when onGlass => Icon(
          CupertinoIcons.person,
          size: 20,
          color: KColors.textPrimary,
        ),
        null => CircleAvatar(
          radius: size / 2,
          backgroundColor: KColors.bgElevated2,
          foregroundColor: KColors.textPrimary,
          child: Icon(Icons.person_rounded, size: size * .62),
        ),
      };
}

/// The page darkens a little under the floating bar once it is scrolled, as
/// one even band without an edge: the drops keep their contrast and no
/// caption runs through between them.
class BarShade extends StatelessWidget {
  const BarShade({super.key, required this.over, required this.height});

  final ValueListenable<bool> over;
  final double height;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    right: 0,
    top: 0,
    height: height,
    child: IgnorePointer(
      child: ValueListenableBuilder<bool>(
        valueListenable: over,
        builder: (context, on, child) => AnimatedOpacity(
          // At its top a page starts below the bar and a picture brings a
          // shade of its own: nothing to darken yet.
          opacity: on ? 1 : 0,
          duration: PaMotion.of(context).normal,
          child: child,
        ),
        child: const PageTopShade(),
      ),
    ),
  );
}

/// Out of the way at once when [away] — «Back» stands in the same place, and
/// a logo still fading looked out from behind it — and softly back.
class _StepAside extends StatelessWidget {
  const _StepAside({required this.away, required this.child});

  final bool away;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: away ? 0 : 1,
    duration: away ? Duration.zero : PaMotion.of(context).instant,
    child: child,
  );
}

/// The page sinks into the dark under the tabs of a phone, eased and without
/// an edge: a caption never runs through the glass half cut.
class _BottomShade extends StatelessWidget {
  const _BottomShade();

  /// How far above the glass the page begins to fade.
  static const _reach = 34.0;

  @override
  Widget build(BuildContext context) {
    // The bar with its insets; the glass begins 10 px down in it.
    final height = MediaQuery.paddingOf(context).bottom + _reach - 10;
    double at(double y) => (y / height).clamp(0.0, 1.0);
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          key: const ValueKey('nav-tabs-shade'),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              // Gone right under the edge of the glass, not half way down
              // it: no piece of a heading looks out over the tabs.
              colors: [
                for (final a in const [0.0, .12, .46, .82, .97, 1.0, 1.0])
                  KColors.bgBase.withValues(alpha: a),
              ],
              stops: [
                0,
                for (final y in const [10.0, 20.0, 30.0, 40.0, 50.0]) at(y),
                1,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The library scan in the corner of a computer's window: a small matte
/// plate while it runs, nothing otherwise.
class _ScanPlate extends StatelessWidget {
  const _ScanPlate();

  @override
  Widget build(BuildContext context) => Services.of(context).scanning
      ? KPanel(
          borderRadius: BorderRadius.circular(18),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: const _ScanProgress(),
        )
      : const SizedBox.shrink();
}

/// BUG-174: a narrow bar shows the sections without words, so films and
/// shows need signs of their own.
IconData barIcon(Section s) => switch (s) {
  Section.shows => CupertinoIcons.tv,
  Section.movies => CupertinoIcons.film,
  _ => _phoneIcons(s).$1,
};

// ---------------------------------------------------------------- phone

class _PhoneLayout extends StatelessWidget {
  const _PhoneLayout({required this.shell, required this.content});

  final AppShellState shell;
  final Widget content;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    // UI-080: the camera and the status bar at the side of an iPhone Duo.
    final side = MediaQuery.paddingOf(context);
    // Section.movies stands for the Library tab (Movies and TV Shows).
    final tabs = [
      Section.home,
      Section.movies,
      if (shell.showTwitch) Section.twitch,
      if (shell.showMusic) Section.music,
      if (shell.showAudiobooks) Section.audiobooks,
      if (shell.showPersonal) Section.personal,
    ];
    final current = shell.section == Section.shows
        ? Section.movies
        : shell.section;
    final idx = tabs.indexOf(current);
    PhoneTab tab(Section s) {
      final (icon, selectedIcon) = _phoneIcons(s);
      return PhoneTab(
        icon: icon,
        selectedIcon: selectedIcon,
        label: s == Section.movies ? l.navLibrary : s.label(l),
      );
    }

    void open(Section s) {
      // UI-062: another section is a soft «page settles» touch.
      if (s != current) Haptics.play(HapticEvent.pageChange);
      s == Section.movies ? shell.selectLibrary() : shell.select(s);
    }

    final bar = PhoneTabBar(
      tabs: [for (final s in tabs) tab(s)],
      // Settings has no tab (it sits behind the avatar on Home, UI-023).
      selected: idx < 0 ? null : idx,
      onSelected: (i) => open(tabs[i]),
      search: tab(Section.search),
      searchSelected: current == Section.search,
      onSearch: () => open(Section.search),
      back: shell.barsBack,
    );
    final typing = MediaQuery.viewInsetsOf(context).bottom > 80;
    return Scaffold(
      key: const ValueKey('nav-tabs'),
      floatingActionButtonLocation: MiniPlayerSpace.location,
      floatingActionButton: MiniPlayerSpace(height: shell.miniHeight, gap: 8),
      // DSN-043: the page runs on under the glass; its scrollables end
      // clear of the bar (KDensity.bottomOf).
      extendBody: true,
      body: Stack(
        children: [
          Positioned.fill(
            child: InlineTitleScope(
              controller: shell.inlineTitle,
              child: ClearOfMiniPlayer(
                height: shell.miniHeight,
                gap: 8,
                child: content,
              ),
            ),
          ),
          const _BottomShade(),
          const _StatusBarScrim(),
          InlineTitleBar(
            controller: shell.inlineTitle,
            enabled: !shell._nestedCanPop,
          ),
          if (shell.section == Section.home && !shell._nestedCanPop)
            Positioned(
              right: 8 + side.right,
              top: MediaQuery.paddingOf(context).top + 4,
              child: IconButton(
                key: const ValueKey('nav-profile'),
                tooltip: l.navProfile,
                onPressed: () => shell.select(Section.settings),
                icon: const _ProfileSign(size: 32),
              ),
            ),
          if (shell.section == Section.home && !shell._nestedCanPop)
            Positioned(
              right: 52 + side.right,
              top: MediaQuery.paddingOf(context).top + 4,
              child: _DownloadsEntry(shell: shell, phone: true),
            ),
          // DIST-032: Wi-Fi and network (Linux with NetworkManager only).
          if (shell.section == Section.home && !shell._nestedCanPop)
            Positioned(
              right: 100 + side.right,
              top: MediaQuery.paddingOf(context).top + 8,
              child: SystemStatusButtons(
                network: NetworkStatusButton(size: 20),
              ),
            ),
          Positioned(
            left: 8 + side.left,
            right: 8 + side.right,
            bottom: 0,
            // Above the tab bar: the body's padding is the bar's height.
            child: Builder(
              builder: (context) => Padding(
                padding: EdgeInsets.only(
                  bottom: 8 + MediaQuery.paddingOf(context).bottom,
                ),
                child: PlayerBarHeight(
                  height: shell.miniHeight,
                  // Under the keyboard with the tab bar, not on top of it
                  // (BUG-480): there is no room to spare while typing.
                  child: Offstage(
                    offstage: typing,
                    child: const ShellMiniPlayer(),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      // DSN-030: a floating glass tab bar, inset from the edges.
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: bar,
        ),
      ),
    );
  }
}

/// Outline and filled glyphs of a phone tab.
(IconData, IconData) _phoneIcons(Section s) => switch (s) {
  Section.home => (CupertinoIcons.house, CupertinoIcons.house_fill),
  Section.movies || Section.shows => (
    CupertinoIcons.play_rectangle,
    CupertinoIcons.play_rectangle_fill,
  ),
  Section.twitch => (
    CupertinoIcons.dot_radiowaves_left_right,
    CupertinoIcons.dot_radiowaves_left_right,
  ),
  Section.music => (CupertinoIcons.music_note_2, CupertinoIcons.music_note_2),
  Section.audiobooks => (CupertinoIcons.book, CupertinoIcons.book_fill),
  Section.personal => (CupertinoIcons.folder, CupertinoIcons.folder_fill),
  Section.search => (CupertinoIcons.search, CupertinoIcons.search),
  Section.settings => (CupertinoIcons.gear, CupertinoIcons.gear_solid),
};
