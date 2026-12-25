// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaCardStyle,
        PaCardTheme,
        PaGlassSettings,
        PaMotion,
        PaPalette,
        PaPerformanceProfile;

import 'account/account_controller.dart';
import 'branding.dart';
import 'config.dart';
import 'fakes/demo_clips.dart';
import 'fakes/fake_library.dart';
import 'fakes/fake_personal_media.dart';
import 'fakes/fake_review_inbox.dart';
import 'features/updates/update_controller.dart' show UpdateController;
import 'features/updates/update_section.dart';
import 'flavor.dart';
import 'integration/library.dart' show UntitledEpisode;
import 'integration/player.dart' show PlayerScreen;
import 'l10n/l10n.dart';
import 'licenses.dart';
import 'achievements/achievement_window.dart';
import 'achievements/foreign_player.dart';
import 'notices/notice_feeds.dart';
import 'notices/notice_host.dart';
import 'personal/personal_screen.dart' show PersonalPrivacy;
import 'platform/app_links.dart'
    show AppLink, AppLinkQueue, DownloadsLink, ItemLink, TwitchLiveLink;
import 'platform/app_menu.dart';
import 'platform/carplay.dart';
import 'platform/continue_widget.dart';
import 'platform/device_fold.dart';
import 'platform/form_factor.dart';
import 'platform/outside_start.dart' show RootRoutes;
import 'platform/reduce_motion.dart';
import 'platform/session_cover.dart';
import 'platform/system_bars.dart';
import 'platform/system_index.dart';
import 'platform/system_shortcuts.dart';
import 'platform/title_handoff.dart';
import 'platform/window_controls.dart';
import 'profiles/just_watch_screen.dart';
import 'profiles/profile_locks.dart';
import 'profiles/profile_picker.dart';
import 'screens/music/player_covers.dart';
import 'screens/onboarding_screen.dart';
import 'screens/server_setup_screen.dart' show openNewServer;
import 'screens/twitch/twitch_channel_screen.dart';
import 'screens/video_opening.dart';
import 'remote/remote_target_host.dart';
import 'services/app_services.dart';
import 'services/notification_taps.dart';
import 'services/smoke_play.dart';
import 'shell/app_shell.dart';
import 'sources/server_notice.dart' show serverIdOfSetupLink;
import 'sync/family_join.dart';
import 'sync/family_notice.dart' show isFamilyNoticeLink;
import 'sync/remote_input.dart';
import 'start/start_trace.dart';
import 'theme/kinolune_theme.dart';
import 'widgets/local_pictures.dart';
import 'widgets/tv_focus.dart';
import 'widgets/tv_idle.dart';
import 'twitch/live_notifications.dart';
import 'twitch/twitch_models.dart';
import 'twitch/twitch_watch_host.dart';
import 'widgets/focusable.dart';
import 'widgets/popup_route_watch.dart';
import 'widgets/semantics_restart.dart';
import 'tv_mode/gamepad_input.dart';
import 'tv_mode/pad_actions.dart';
import 'tv_mode/tv_mode.dart';
import 'widgets/secret_storage_text.dart';

class KinoluneApp extends StatefulWidget {
  const KinoluneApp({
    super.key,
    required this.services,
    required this.formFactor,
    this.initialSection = Section.home,
    this.libmpvMissing = false,
    this.menuBar,
    this.performance = PaPerformanceProfile.full,
    this.shortcuts,
    this.desktopOs,
    this.demoClips = const DemoClips(),
  });

  /// PKG-013: the video of the demo library (tests give their own).
  final DemoClips demoClips;

  /// DSN-012: the device performance profile; reduced turns the liquid
  /// glass opaque (no backdrop blur) and the ambient light still.
  final PaPerformanceProfile performance;

  /// The macOS menu bar (UI-022); null = on macOS only (tests force it).
  final bool? menuBar;

  /// Its Ctrl shortcuts without the menu bar (UI-022); null = on Windows
  /// and Linux, not on TV.
  final bool? shortcuts;

  /// Whose desktop keys apply (F11, Ctrl+Q on Linux; UI-022); null = this
  /// system's (tests pick one).
  final DesktopOs? desktopOs;

  /// Shows a dismissible banner: libmpv could not be loaded (Linux).
  final bool libmpvMissing;

  final AppServices services;
  final FormFactor formFactor;
  final Section initialSection;

  @override
  State<KinoluneApp> createState() => _KinoluneAppState();
}

class _KinoluneAppState extends State<KinoluneApp> {
  late AppServices _services = widget.services;
  late bool _showLibmpvWarning = widget.libmpvMissing;

  /// UI-026: notice buttons act under the app's navigator.
  final _navigatorKey = GlobalKey<NavigatorState>();
  // DSN-034: dialogs and menus on the root navigator hide the banner.
  final _popupWatch = PopupRouteWatch();
  final _videoOpening = VideoOpeningWatch();
  final _rootRoutes = RootRoutes();
  late NoticeFeeds _noticeFeeds = NoticeFeeds(_services);

  /// UI-040: the Continue row on the home screen of an iPhone or iPad.
  /// UI-078: on the desktop of a Mac and in the menu of the app's icon.
  late ContinueWidget _continueWidget = _newContinueWidget(_services);

  static ContinueWidget _newContinueWidget(AppServices services) {
    final account = AppConfig.demo || AppConfig.accountBackendUrl.isEmpty
        ? null
        : sharedAccountController(services.secureStore);
    return ContinueWidget(
      services,
      account: account,
      signedIn: account == null
          ? null
          : () => account.phase == AccountPhase.signedIn,
      shortcuts: SystemShortcuts(services),
    );
  }

  /// UI-077: the library for Siri, Shortcuts and Spotlight; never the demo.
  late final SystemIndex _systemIndex = SystemIndex(widget.services);

  /// UI-082: the title on screen for the user's other Apple devices; never
  /// the demo.
  late final TitleHandoff _titleHandoff = TitleHandoff(widget.services);

  /// BUG-267: the lock screen of a phone is seen without the app's PIN.
  late final SessionCover _sessionCover = SessionCover(
    widget.services.profileControl,
  );

  /// App Lock and Settings/Search locks follow the app to the background
  /// and back (UI-015).
  DateTime? _hiddenAt;
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onShow: () {
      // UI-050: iOS closed the connections while the app slept.
      final since = _hiddenAt;
      _hiddenAt = null;
      if (since == null || defaultTargetPlatform != TargetPlatform.iOS) return;
      if (DateTime.now().difference(since) > const Duration(seconds: 10)) {
        _services.sync.reconnect().ignore();
      }
    },
    onHide: () {
      _hiddenAt = DateTime.now();
      _services.profileControl.onBackground();
      // MUS-003: the queue and playhead survive the app being killed.
      _services.musicQueue.save().ignore();
    },
  );

  /// TV-005: a computer in «Режим ТВ» is a TV.
  FormFactor get _formFactor => _services.tvMode.formFactor(widget.formFactor);

  late final GamepadInput? _gamepad = _services.tvMode.supported
      ? GamepadInput(
          actions: ShellPadActions(
            () => _services.tvMode,
            navigator: _navigatorKey,
            locked: () => _services.profileControl.locked,
          ),
        )
      : null;

  @override
  void initState() {
    super.initState();
    _gamepad?.start();
    registerAppLicenses();
    usePlayerCovers();
    _lifecycle;
    _noticeFeeds.start();
    _sessionCover.start();
    _continueWidget.start().ignore();
    if (!AppConfig.demo) {
      _systemIndex.start().ignore();
      _titleHandoff.start();
    }
    // PKG-021: release smoke test, only with KINOLUNE_SMOKE_PLAY set.
    armSmokePlay(_navigatorKey, () => _services);
    // QA-015: a tap on "X is live" opens the channel.
    NotificationTaps.instance.listen(_onNotificationTap);
  }

  /// BUG-267: taps that came under the App Lock pad or «Who is watching?».
  /// Not in [AppLinkQueue]: a "just watch" profile has no shell to take them.
  final _waitingTaps = <String>[];

  bool get _tapsWait {
    final profiles = _services.profileControl;
    return profiles.locked || profiles.pickerPending;
  }

  /// Opens them once a person who may see the app is there: after the frame
  /// that shows the shell of the picked profile.
  void _openWaitingTaps() {
    if (_waitingTaps.isEmpty || _tapsWait) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _tapsWait) return;
      final taps = [..._waitingTaps];
      _waitingTaps.clear();
      taps.forEach(_onNotificationTap);
    });
  }

  /// A tap on one of the app's notifications: `twitch/channel/<login>`
  /// opens that channel's page over whatever is on screen.
  void _onNotificationTap(String payload) {
    // «Mute channel» opens nothing and works at once.
    if (LiveNotificationLink.parse(payload) is! LiveMuteLink) {
      final profiles = _services.profileControl;
      // BUG-272: "just watch" has none of these pages, and the next profile
      // must not get them. Before the choice nobody is in the mode yet.
      if (profiles.justWatchActive && !profiles.pickerPending) return;
      if (_tapsWait) {
        _waitingTaps.add(payload);
        return;
      }
    }
    // TWI-050: "Watch", "Mute channel" and a group of live channels.
    if (LiveNotificationLink.parse(payload) case final live?) {
      _onLiveNotification(live, payload);
      return;
    }
    // BUG-072: «Найдено ваше устройство» opens Home with the join offer.
    if (isFamilyNoticeLink(payload)) {
      _onFamilyNotice(payload);
      return;
    }
    // EXT-003: a download that is ready, a new episode. The link waits for
    // the shell, and so for a lock or the profile picker.
    final link = AppLink.parse(payload);
    if (link is ItemLink || link is DownloadsLink) {
      AppLinkQueue.instance.add(link!);
      return;
    }
    final login = twitchChannelOfPayload(payload);
    // SRV-023: «Найден новый сервер» shown by the app itself (a push).
    final serverId = serverIdOfSetupLink(payload);
    if ((login == null && serverId == null) || !mounted) return;
    final nav = _navigatorKey.currentState;
    if (nav == null) {
      // A tap that started the app comes before the first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_navigatorKey.currentState != null) _onNotificationTap(payload);
      });
      return;
    }
    if (serverId != null) {
      openNewServer(nav.context, serverId).ignore();
      return;
    }
    if (login == null) return;
    final favorite = _services.twitch.favorites
        .where((f) => f.login == login)
        .firstOrNull;
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => TwitchChannelScreen(
          channel: TwitchChannel(
            login: login,
            displayName: favorite?.displayName ?? login,
            userId: favorite?.userId,
            avatarUrl: favorite?.avatarUrl,
          ),
        ),
      ),
    );
  }

  /// «Найдено ваше устройство» (BUG-072): back to Home, where the banner
  /// offers to join.
  void _onFamilyNotice(String payload) {
    if (!mounted) return;
    final nav = _navigatorKey.currentState;
    if (nav == null) {
      // A tap that started the app comes before the first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_navigatorKey.currentState != null) _onNotificationTap(payload);
      });
      return;
    }
    nav.popUntil((r) => r.isFirst);
    _shellBelow(nav.context)?.select(Section.home);
  }

  /// A live notification (TWI-050): the stream in the player, the bell off,
  /// or Home with its "Live now" shelf for a group.
  void _onLiveNotification(LiveNotificationLink link, String payload) {
    if (!mounted) return;
    if (link case LiveMuteLink(:final login)) {
      unawaited(_services.liveNotifications.muteChannel(login));
      return;
    }
    // Twitch hidden (Settings, a restricted profile): nothing to open.
    if (!_services.twitchVisible) return;
    final nav = _navigatorKey.currentState;
    if (nav == null) {
      // A tap that started the app comes before the first frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_navigatorKey.currentState != null) _onNotificationTap(payload);
      });
      return;
    }
    switch (link) {
      case LiveWatchLink(:final login):
        // BUG-272: as a link, in place of what plays now.
        AppLinkQueue.instance.add(TwitchLiveLink(login));
      case LiveGroupLink():
        nav.popUntil((r) => r.isFirst);
        _shellBelow(nav.context)?.select(Section.home);
      case LiveMuteLink():
        break;
    }
  }

  /// «Домой» of a remote (UI-050): the player closes, Home shows its top.
  void _goHome() {
    final nav = _navigatorKey.currentState;
    if (nav == null) return;
    nav.popUntil((r) => r.isFirst);
    final shell = _shellBelow(nav.context);
    shell?.select(Section.home);
    shell?.navigatorOf(Section.home)?.popUntil((r) => r.isFirst);
  }

  /// The shell under [context] (the root navigator's), if any.
  static AppShellState? _shellBelow(BuildContext context) {
    AppShellState? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is AppShellState) {
        found = e.state as AppShellState;
        return;
      }
      e.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  @override
  void dispose() {
    NotificationTaps.instance.unlisten(_onNotificationTap);
    _noticeFeeds.dispose();
    _sessionCover.dispose();
    _continueWidget.dispose();
    _systemIndex.dispose();
    _titleHandoff.dispose();
    _gamepad?.stop();
    _lifecycle.dispose();
    _leaveDemoFocus.dispose();
    super.dispose();
  }

  /// The demo, kept for the next visit in this run.
  AppServices? _demo;
  bool _openingDemo = false;

  /// The way out of the demo, for the D-pad.
  final _leaveDemoFocus = FocusNode(debugLabel: 'demo leave');

  bool get _inDemo => _demo != null && identical(_services, _demo);

  /// PKG-013: with clips in the build the demo has only what plays;
  /// without them it is the one of pictures.
  Future<void> _useDemo() async {
    if (_openingDemo || _inDemo) return;
    _openingDemo = true;
    try {
      final demo = _demo ??= await _makeDemo();
      if (mounted) _switchTo(demo);
    } finally {
      _openingDemo = false;
    }
  }

  Future<AppServices> _makeDemo() async {
    final own = widget.services;
    final clips = await widget.demoClips.library();
    final demo = AppServices(
      library: clips ?? FakeLibrary.demo(openFilms: true),
      secureStore: own.secureStore,
      preferences: own.preferences,
      playerEngineFactory: own.playerEngineFactory,
      // BUG-347: About speaks of this build, not of the demo.
      buildInfo: own.buildInfo,
      updates: own.updates,
      personal: clips == null ? FakePersonalMedia.demo() : null,
      reviewInbox: clips == null ? FakeReviewInbox.demo() : null,
    );
    await demo.init();
    return demo;
  }

  /// Back to the user's own library, i.e. to the setup.
  void _leaveDemo() {
    final demo = _services;
    if (!_inDemo) return;
    _navigatorKey.currentState?.popUntil((r) => r.isFirst);
    unawaited(demo.music.stop());
    // A language picked in the demo stays.
    if (demo.locale.value != widget.services.locale.value) {
      unawaited(widget.services.setLocale(demo.locale.value));
    }
    _switchTo(widget.services);
  }

  void _switchTo(AppServices services) {
    _noticeFeeds.dispose();
    _noticeFeeds = NoticeFeeds(services)..start();
    _continueWidget.dispose();
    _continueWidget = _newContinueWidget(services);
    // The home screen shows the user's library, never the demo: a card would
    // stay there after the app is closed and lead nowhere.
    if (identical(services, widget.services)) _continueWidget.start().ignore();
    CarPlay.current?.use(services);
    setState(() => _services = services);
  }

  /// DSN-036: makes the palette [name] (null or unknown = the default one)
  /// active. Screens read [KColors] while they build, so after a change
  /// every element below is rebuilt once; navigation and state are kept.
  void _usePalette(BuildContext context, String? name) {
    final palette = PaPalette.values[name] ?? KColors.defaultPalette;
    if (palette == KColors.palette) return;
    KColors.palette = palette;
    final root = context as Element;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      void rebuild(Element e) {
        e.markNeedsBuild();
        e.visitChildren(rebuild);
      }

      root.visitChildren(rebuild);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _services.tvMode,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final tv = _formFactor == FormFactor.tv;
    return FormFactorScope(
      formFactor: _formFactor,
      child: Services(
        services: _services,
        // DSN-036: the palette picked for comparison in «Оформление».
        child: ValueListenableBuilder<String?>(
          valueListenable: _services.designPalette,
          builder: (context, palette, _) {
            _usePalette(context, palette);
            return ValueListenableBuilder<Locale?>(
              valueListenable: _services.locale,
              // BUG-134: iOS «Reduce Motion» for every screen and route.
              builder: (context, locale, _) => SemanticsRestart(
                tag: _services.tvMode.on,
                child: LocalPictures(
                  library: _services.library,
                  onFound: _services.music.artworkFound,
                  child: SystemReduceMotion(
                    // UI-080: the fold of a half-open iPhone Duo.
                    child: FoldMedia(
                      child: WindowControlsPadding(child: _app(tv, locale)),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// UI-026: in-app notice banners over everything but App Lock; UI-027:
  /// typing on the TV from a phone.
  Widget _notices(Widget child) => TvIdleWatcher(
    // TV-003: idle dim on a TV after a few seconds without the remote.
    enabled: _formFactor == FormFactor.tv,
    child: _noticesInner(child),
  );

  Widget _noticesInner(Widget child) => PersonalPrivacy(
    child: RemoteInputHost(
      sync: _services.sync,
      notices: _services.notices,
      navigatorKey: _navigatorKey,
      tv: _formFactor == FormFactor.tv,
      phone: _formFactor == FormFactor.phone,
      // SUB-005: the TV's card and the phone's notice (UI-027).
      appNotifier: _services.notifier,
      // UI-050: a phone controls the player here.
      child: RemoteTargetHost(
        services: _services,
        navigatorKey: _navigatorKey,
        enabled: _formFactor != FormFactor.phone,
        goHome: _goHome,
        // SYNC-015: «“TV” wants to join» on every trusted device.
        child: TwitchWatchHost(
          controller: _services.twitchWatch,
          notifier: _services.notifier,
          navigatorKey: _navigatorKey,
          phone: _formFactor == FormFactor.phone,
          tv: _formFactor == FormFactor.tv,
          child: FamilyJoinHost(
            sync: _services.sync,
            canShareSources: () => hasShareableSources(_services.sourceManager),
            navigatorKey: _navigatorKey,
            child: InAppNoticeHost(
              notices: _services.notices,
              navigatorKey: _navigatorKey,
              // BUG-016: cards wait while a video plays.
              held: PlayerScreen.anyOpen,
              // BUG-177: and while a dialog or a menu is open.
              popups: PopupRouteWatch.open,
              // DSN-053: under the floating bar of the sections.
              top: AppShell.chromeTop,
              // SUB-023: unlocked achievements, over a playing video too.
              child: AchievementWindowHost(
                controller: _services.achievements,
                held: ForeignPlayer.open,
                child: child,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// The update banner (PKG-022), out of the way while a dialog, sheet or
  /// menu is open (DSN-034): it is drawn above the navigator, so a modal
  /// barrier would not cover it.
  Widget _updateBanner(
    UpdateController updates, {
    required bool tv,
    bool safeTop = false,
  }) => ValueListenableBuilder<int>(
    valueListenable: PopupRouteWatch.open,
    builder: (context, popups, banner) {
      final hidden = popups > 0;
      return IgnorePointer(
        ignoring: hidden,
        child: ExcludeFocus(
          excluding: hidden,
          child: ExcludeSemantics(
            excluding: hidden,
            child: AnimatedOpacity(
              key: const ValueKey('update-banner-popup-fade'),
              opacity: hidden ? 0 : 1,
              duration: PaMotion.of(context).fast,
              child: banner,
            ),
          ),
        ),
      );
    },
    child: UpdateBanner(controller: updates, atBottom: tv, safeTop: safeTop),
  );

  Widget _app(bool tv, Locale? locale) => MaterialApp(
    title: kAppName,
    navigatorKey: _navigatorKey,
    navigatorObservers: [_popupWatch, _videoOpening, _rootRoutes],
    // null = system locale; unsupported system locales fall back to
    // English (the first supported locale).
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    debugShowCheckedModeBanner: false,
    theme: buildKinoluneTheme(_formFactor),
    darkTheme: buildKinoluneTheme(_formFactor),
    themeMode: ThemeMode.dark,
    scrollBehavior: KScrollBehavior(_formFactor),
    shortcuts: {
      ...WidgetsApp.defaultShortcuts,
      // D-pad centre / remote OK.
      const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
    },
    // On TV, the focus highlight must always be visible.
    builder: (context, child) {
      // TV-005: in the TV mode of a computer TvMode has done it already.
      if (tv && !_services.tvMode.on) {
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
      }
      // UI-022: the macOS menu bar; its Ctrl shortcuts on Windows and
      // Linux (not on TV: the remote has no Ctrl). DSN-012: glass settings
      // of the device for every screen.
      // DSN-030: «Уменьшить прозрачность» from Settings → Interface turns
      // the glass opaque and the drifting light off on every screen (the
      // system high-contrast flag does the same inside PaGlassSettings).
      // DSN-031: by default it follows the system «reduce transparency»
      // flag (iOS, iPadOS, macOS, Windows), live; AppServices gives the
      // value in effect.
      final Widget page = ValueListenableBuilder<bool>(
        valueListenable: _services.reduceTransparency,
        builder: (context, reduceTransparency, _) => PaGlassSettings(
          // DSN-030: the glass of the active palette (№12 by default).
          scheme: KColors.glass,
          performance: widget.performance,
          reduceTransparency: reduceTransparency,
          // DSN-030: PaCard / PaCardHover in the palette and this density.
          child: PaCardTheme(
            style: PaCardStyle(
              radius: KDensity.forFactor(_formFactor).cardRadius,
              progressFill: KColors.accent,
              progressTrack: KColors.scheme.cardProgressTrack,
            ),
            child: AppMenuBar(
              enabled: widget.menuBar,
              // TV-005: a computer keeps its keyboard.
              shortcuts: tv && !_services.tvMode.on ? false : widget.shortcuts,
              os: widget.desktopOs,
              child: KeepFocusVisible(
                enabled: !tv,
                // TV-002: the D-pad moves by rows and remembers each row's place.
                child: TvFocusEngine(
                  enabled: tv,
                  above: _leaveDemoFocus,
                  child: ListenableBuilder(
                    listenable: Listenable.merge([
                      _services,
                      PlayerScreen.anyOpen,
                    ]),
                    builder: (context, _) {
                      _openWaitingTaps();
                      final l = context.l10n;
                      // BUG-014: episodes without a title of their own are named
                      // in the UI language («Серия 13»).
                      UntitledEpisode.title = (n) =>
                          l.showEpisodeUntitled(n ?? 0);
                      // UI-015: App Lock covers everything until the PIN; the app
                      // under it keeps its state but takes no focus.
                      final profiles = _services.profileControl;
                      final locked = _services.loaded && profiles.locked;
                      // UI-081: nor do the menus and shortcuts reach it.
                      AppMenuModel.instance.locked = locked;
                      if (locked) {
                        return Stack(
                          children: [
                            Positioned.fill(
                              child: ExcludeFocus(
                                child: ExcludeSemantics(
                                  child: TickerMode(
                                    enabled: false,
                                    child: child!,
                                  ),
                                ),
                              ),
                            ),
                            Positioned.fill(
                              child: Overlay(
                                initialEntries: [
                                  OverlayEntry(
                                    builder: (_) =>
                                        AppLockScreen(controller: profiles),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      }
                      // CORE-007: once, after the first-run setup.
                      final secretNotice =
                          _services.loaded &&
                          !_services.onboardingPending &&
                          _services.secretNoticePending;
                      // PKG-018: always in the tree of full builds, empty until the
                      // daily check finds a release.
                      // UI-076: the place of the banners is always there, so
                      // the page under them is not moved in the tree.
                      final updates = AppFlavor.selfUpdate
                          ? _services.updates
                          : null;
                      // BUG-016: nothing over the video while a player is open; the
                      // banners come back when it closes, unless dismissed.
                      // BUG-275: the navigator stays where it is in the tree
                      // whatever banners there are. Moved by its global key, it
                      // made the pages under the player ask for the focus again,
                      // and the first film got no keys.
                      final banners = !PlayerScreen.anyOpen.value;
                      final libmpvWarning = banners && _showLibmpvWarning;
                      final demoBanner = banners && _inDemo;
                      final secretBanner = banners && secretNotice;
                      // UI-076: known only once the secret store is open,
                      // after the first screen. It takes a strip under the
                      // page on every screen, as on TV: above, the page
                      // would jump; over the page, it would hide the title
                      // and the Back button until it is dismissed.
                      final secrets = secretBanner
                          ? _TopBanner(
                              key: const ValueKey('secret-fallback-notice'),
                              icon: Icons.lock_open_outlined,
                              text: secretFallbackNotice(
                                l,
                                _services.secretStorage,
                              ),
                              action: l.secretsNoticeOk,
                              below: true,
                              onAction: () =>
                                  unawaited(_services.dismissSecretNotice()),
                            )
                          : null;
                      return _notices(
                        Column(
                          children: [
                            if (libmpvWarning)
                              _TopBanner(
                                icon: Icons.warning_amber_rounded,
                                text: l.appLibmpvMissing(kAppName),
                                action: l.commonDismiss,
                                onAction: () =>
                                    setState(() => _showLibmpvWarning = false),
                              ),
                            // PKG-013: what is on screen is not the
                            // user's, and the way back.
                            if (demoBanner)
                              _TopBanner(
                                key: const ValueKey('demo-banner'),
                                icon: Icons.auto_awesome_outlined,
                                iconColor: KColors.accent,
                                text: l.demoBanner,
                                action: l.demoLeave,
                                actionKey: const ValueKey('demo-leave'),
                                actionFocus: _leaveDemoFocus,
                                safeTop: !libmpvWarning,
                                onAction: _leaveDemo,
                              ),
                            Expanded(
                              key: const ValueKey('app-pages'),
                              // DSN-034: on TV the banner takes a slot
                              // under the pages, so they end above it:
                              // rows scroll into view and focus never
                              // goes under the glass. The sections
                              // capsule at the top stays reachable.
                              child: tv
                                  ? Column(
                                      children: [
                                        Expanded(
                                          child: MediaQuery.removePadding(
                                            context: context,
                                            removeTop:
                                                libmpvWarning || demoBanner,
                                            child: child!,
                                          ),
                                        ),
                                        // The slot is page, not a strip.
                                        if (secrets != null ||
                                            (banners && updates != null))
                                          ColoredBox(
                                            color: KColors.bgBase,
                                            child: Column(
                                              children: [
                                                ?secrets,
                                                if (banners && updates != null)
                                                  _updateBanner(
                                                    updates,
                                                    tv: true,
                                                  ),
                                              ],
                                            ),
                                          ),
                                      ],
                                    )
                                  // PKG-022: the strip announces a new
                                  // release too (with its changelog), not a
                                  // notice card. DSN-034: it floats over the
                                  // page, so its glass blurs the page under
                                  // it and the page does not jump when it
                                  // shows or grows; centred on the content
                                  // beside the sidebar or the rail.
                                  : Column(
                                      children: [
                                        Expanded(
                                          child: MediaQuery.removePadding(
                                            context: context,
                                            // The banner above has taken the
                                            // status bar's space.
                                            removeTop:
                                                libmpvWarning || demoBanner,
                                            // The strip below pads for the
                                            // edge of the screen.
                                            removeBottom: secrets != null,
                                            child: Stack(
                                              children: [
                                                Positioned.fill(child: child!),
                                                if (banners && updates != null)
                                                  ListenableBuilder(
                                                    listenable:
                                                        Listenable.merge([
                                                          AppShell.chromeLeft,
                                                          AppShell.chromeTop,
                                                        ]),
                                                    // DSN-053: under the
                                                    // floating bar, not on
                                                    // its buttons.
                                                    builder: (_, banner) =>
                                                        Positioned(
                                                          top: AppShell
                                                              .chromeTop
                                                              .value,
                                                          left: AppShell
                                                              .chromeLeft
                                                              .value,
                                                          right: 0,
                                                          child: banner!,
                                                        ),
                                                    child: _updateBanner(
                                                      updates,
                                                      tv: false,
                                                      safeTop:
                                                          !libmpvWarning &&
                                                          !demoBanner,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        ?secrets,
                                      ],
                                    ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      // BUG-276: under the bars on every Android, not only from 15 on.
      return AndroidSystemBars(
        enabled: !tv,
        child: _services.tvMode.supported
            ? TvModeScale(
                enabled: _services.tvMode.on,
                interfaceSize: _services.tvMode.interfaceSize,
                child: page,
              )
            : page,
      );
    },
    home: ListenableBuilder(
      listenable: _services,
      builder: (context, _) {
        if (!_services.loaded) {
          return const Scaffold(body: SizedBox.shrink());
        }
        // UI-076: the first screen of the trace; Home marks itself when its
        // rows are read.
        if (_services.onboardingPending ||
            _services.profileControl.pickerPending ||
            _services.profileControl.justWatchActive) {
          StartTrace.instance.mark('home');
        }
        if (_services.onboardingPending) {
          return OnboardingScreen(
            onTryDemo: _useDemo,
            onFinish: () => unawaited(_services.completeOnboarding()),
          );
        }
        final profiles = _services.profileControl;
        // UI-015: "who is watching?" at start (two or more profiles).
        if (profiles.pickerPending) {
          return const ProfilePickerScreen(atStart: true);
        }
        // UI-047: a "just watch" profile sees only its screen of large
        // cards, never the shell (no navigation, settings or menus).
        if (profiles.justWatchActive) {
          return JustWatchScreen(
            key: ValueKey(('just-watch', profiles.active?.id)),
          );
        }
        // A new profile starts with fresh navigation: nothing the previous
        // one had open stays on screen.
        return AppShell(
          key: ValueKey((_services, profiles.active?.id)),
          initialSection: widget.initialSection,
        );
      },
    ),
  );
}

/// A notice across the app with one action, above the pages or [below] them.
class _TopBanner extends StatelessWidget {
  const _TopBanner({
    super.key,
    required this.icon,
    required this.text,
    required this.action,
    required this.onAction,
    this.iconColor,
    this.actionKey,
    this.actionFocus,
    this.safeTop = true,
    this.below = false,
  });

  final IconData icon;
  final String text;
  final String action;
  final VoidCallback onAction;

  /// Null: the colour of a warning.
  final Color? iconColor;
  final Key? actionKey;
  final FocusNode? actionFocus;

  /// Pads for the status bar; only the topmost banner does.
  final bool safeTop;

  /// Under the pages: pads for the bottom edge, not for the status bar.
  final bool below;

  @override
  Widget build(BuildContext context) => Material(
    color: KColors.bgElevated2,
    child: SafeArea(
      top: safeTop && !below,
      bottom: below,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
        child: Row(
          children: [
            Icon(icon, color: iconColor ?? KColors.statusWarning),
            const SizedBox(width: 12),
            Expanded(child: Text(text)),
            TextButton(
              key: actionKey,
              focusNode: actionFocus,
              onPressed: onAction,
              child: Text(action),
            ),
          ],
        ),
      ),
    ),
  );
}
