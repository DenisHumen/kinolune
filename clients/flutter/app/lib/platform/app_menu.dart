// SPDX-License-Identifier: MPL-2.0
//
// The macOS menu bar (UI-022, ADR-0117; 01 §2.4): Kinolune · File · View ·
// Playback · Window · Help with the standard shortcuts. Flutter's
// `PlatformMenuBar` puts the menus into the native NSMenu; Hide, Quit,
// Services, Full Screen, Minimize and Zoom are the system's own items
// (`PlatformProvidedMenuItem`). The menus act on the shell of the active
// profile ([AppMenuModel]); before there is one (onboarding, the profile
// picker) its items are disabled. Playback goes to whatever plays now, as
// the system media keys do ([SystemMediaSession]).
//
// An iPad has the same menus (UI-081, ADR-NNNN): the menu bar of iPadOS 26 and
// the list of shortcuts while ⌘ is held. The iOS engine draws no menus, so
// they go over a channel of our own to ios/Runner/AppMenu.swift, in the same
// words as to macOS. What the system has itself (closing the window, full
// screen, the volume keys) is not in them there.
//
// Windows and Linux have no menu bar: their windows keep the plain native
// title bar (runner), as research 01 §4.10 asks. They get the menu's
// shortcuts with Ctrl instead of ⌘ ([buildDesktopShortcuts]): Ctrl+1…7 for
// the sections, Ctrl+F search, Ctrl+, settings, Ctrl+O sources (⇧⌘O on macOS,
// where ⌘O opens a file, UI-079); plus what
// those systems have of their own: F11 fullscreen (both) and Ctrl+Q quit
// (Linux; on Windows that is Alt+F4 of the system). On every desktop the
// mouse's Back button is Back ([AppMenuBar]).

import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kBackMouseButton;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../screens/about_screen.dart';
import '../screens/sources_screen.dart';
import '../services/external_links.dart';
import '../shell/app_shell.dart';
import 'app_links.dart';
import 'open_files.dart' show showOpenProblem;
import 'open_recent.dart';

/// The menus of iPhone and iPad (ios/Runner/AppMenu.swift).
const kIosMenuChannel = OptionalMethodChannel('app.kinolune/menu');

const _windowChannel = MethodChannel('app.kinolune/window');

/// Help: the project's README; problems: a new issue.
const kHelpUrl = '$kRepoUrl#readme';
const kReportIssueUrl = '$kRepoUrl/issues/new/choose';

/// Whether this build has the menus: the menu bar of macOS and iPadOS, the
/// ⌘ list of a keyboard on an iPad or iPhone.
bool get appMenuPlatform => !kIsWeb && (Platform.isMacOS || Platform.isIOS);

/// Whether this build takes the Ctrl shortcuts of the menu (Windows, Linux).
bool get desktopShortcutsPlatform =>
    !kIsWeb && (Platform.isWindows || Platform.isLinux);

/// The desktop systems whose conventions differ (UI-022).
enum DesktopOs { macos, windows, linux }

/// The desktop this build runs on; null on phones, TV boxes and the web.
DesktopOs? get currentDesktopOs {
  if (kIsWeb) return null;
  if (Platform.isMacOS) return DesktopOs.macos;
  if (Platform.isWindows) return DesktopOs.windows;
  if (Platform.isLinux) return DesktopOs.linux;
  return null;
}

/// The shell the menu bar acts on and the sections it may open.
class AppMenuModel extends ChangeNotifier {
  AppMenuModel();

  /// The app's model (the shell attaches itself after every frame).
  static final AppMenuModel instance = AppMenuModel();

  AppShellState? _shell;
  List<Section> _sections = const [];
  bool _notifyScheduled = false;
  bool _covered = false;
  bool _locked = false;

  /// Null also under App Lock: nothing acts on the app behind the PIN.
  AppShellState? get shell => _locked ? null : _shell;

  /// The player, a dialog or another page is over the shell
  /// ([AppMenuCover]); a stream in the corner of it (TWI-051) is not.
  bool get covered => _covered;
  set covered(bool value) {
    if (value == _covered) return;
    _covered = value;
    _notify();
  }

  /// App Lock is over everything.
  bool get locked => _locked;
  set locked(bool value) {
    if (value == _locked) return;
    _locked = value;
    _notify();
  }

  /// Sections of the navigation now (Twitch, Music… come and go).
  List<Section> get sections => _sections;

  void attach(AppShellState shell, List<Section> sections) {
    if (identical(shell, _shell) && listEquals(sections, _sections)) return;
    _shell = shell;
    _sections = List.unmodifiable(sections);
    _notify();
  }

  void detach(AppShellState shell) {
    if (!identical(shell, _shell)) return;
    _shell = null;
    _sections = const [];
    _notify();
  }

  /// Out of the build and the unmount of the shell: the menu bar sits above
  /// it.
  void _notify() {
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      notifyListeners();
    });
  }
}

/// Tells the menus whether [child], the shell, is the page on top.
class AppMenuCover extends StatelessWidget {
  const AppMenuCover({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    AppMenuModel.instance.covered = !(ModalRoute.isCurrentOf(context) ?? true);
    return child;
  }
}

/// What the menu items do; tests record the calls.
abstract class AppMenuActions {
  void openSection(Section section);
  void openSettings();
  void openAbout();
  void openSources();

  /// UI-079: the open panel, a file opened before, and forgetting them.
  void openFile();
  void openRecent(RecentFile file);
  void clearRecent();
  void search();
  void back();
  void closeWindow();

  /// The window fills the screen or leaves it (F11 on Windows and Linux).
  void toggleFullscreen();

  /// «Режим ТВ» on and off (TV-005).
  void toggleTvMode();

  /// Quits the app (Ctrl+Q on Linux).
  void quit();
  void playback(MediaSessionCommand command);
  void togglePlay();

  /// UI-081: a jump, the track panels and the volume of what plays.
  void seek({required bool forward});
  void openAudio();
  void openSubtitles();
  void changeVolume({required bool up});
  void toggleMute();
  void openHelp();
  void reportIssue();
}

/// The menu items acting on [model]'s shell.
class ShellMenuActions implements AppMenuActions {
  ShellMenuActions(this.model, {SystemMediaSession? session})
    : _session = session ?? SystemMediaSession.instance;

  final AppMenuModel model;
  final SystemMediaSession _session;

  AppShellState? get _shell {
    final s = model.shell;
    return s != null && s.mounted ? s : null;
  }

  @override
  void openSection(Section section) => _shell?.select(section);

  @override
  void openSettings() => _shell?.select(Section.settings);

  void _pushSettings(Widget page) {
    final shell = _shell;
    if (shell == null) return;
    shell.select(Section.settings);
    // Settings behind a restricted profile's PIN have no navigator.
    final nav = shell.navigatorOf(Section.settings);
    nav?.popUntil((r) => r.isFirst);
    unawaited(nav?.push(MaterialPageRoute<void>(builder: (_) => page)));
  }

  @override
  void openAbout() => _pushSettings(const AboutScreen());

  @override
  void openSources() => _pushSettings(const SourcesScreen());

  @override
  void openFile() => unawaited(OpenRecent.instance.pick().then(_play));

  @override
  void openRecent(RecentFile file) => unawaited(_openRecent(file));

  Future<void> _openRecent(RecentFile file) async {
    final uri = await OpenRecent.instance.open(file);
    if (uri != null) return _play([uri]);
    final shell = _shell;
    if (shell == null || !shell.mounted) return;
    showOpenProblem(shell, shell.context.l10n.openFilesMissing);
  }

  void _play(List<String> files) =>
      AppLink.fromArguments(files).forEach(AppLinkQueue.instance.add);

  @override
  void clearRecent() => unawaited(OpenRecent.instance.clear());

  @override
  void search() => _shell?.openSearch();

  /// Back as the system's Back does: the top route first (the player, a
  /// dialog, a page over the shell), then the shell's own Back (its
  /// section's pages, then Home). At Home with nothing open it does
  /// nothing: Back never quits a desktop app.
  @override
  void back() {
    final shell = _shell;
    if (shell == null) return;
    unawaited(Navigator.of(shell.context, rootNavigator: true).maybePop());
  }

  @override
  void closeWindow() => unawaited(_invokeWindow('close'));

  @override
  void toggleFullscreen() =>
      unawaited(setWindowFullscreen(!windowFullscreen.value));

  @override
  void toggleTvMode() => _shell?.toggleTvMode();

  @override
  void quit() => unawaited(quitApp());

  /// The same from the quick menu of the TV mode (DSN-064).
  static Future<void> leaveApp() => quitApp();

  /// Cancelable: the app may still save its state as on closing the window.
  /// Tests replace it (the test binding never exits).
  @visibleForTesting
  static Future<void> Function() quitApp = () =>
      ServicesBinding.instance.exitApplication(AppExitType.cancelable);

  @override
  void playback(MediaSessionCommand command) => _session.send(command);

  @override
  void togglePlay() => _session.togglePlay();

  MediaSessionControls? get _controls => _session.active?.controls;

  @override
  void seek({required bool forward}) => _session.seekBy(forward: forward);

  @override
  void openAudio() => _controls?.openAudio?.call();

  @override
  void openSubtitles() => _controls?.openSubtitles?.call();

  @override
  void changeVolume({required bool up}) =>
      _controls?.changeVolume?.call(up ? 5 : -5);

  @override
  void toggleMute() => _controls?.toggleMute?.call();

  @override
  void openHelp() => unawaited(openExternalLink(Uri.parse(kHelpUrl)));

  @override
  void reportIssue() => unawaited(openExternalLink(Uri.parse(kReportIssueUrl)));

  Future<void> _invokeWindow(String method) async {
    try {
      await _windowChannel.invokeMethod<void>(method);
    } on MissingPluginException {
      // Not macOS.
    } on PlatformException catch (e) {
      debugPrint('Window $method failed: $e');
    }
  }
}

/// Which items of the menus can do something now; the others are greyed out
/// (UI-081).
@immutable
class MenuPlayback {
  const MenuPlayback({
    this.active = false,
    this.next = false,
    this.previous = false,
    this.seek = false,
    this.audio = false,
    this.subtitles = false,
    this.volume = false,
  });

  /// Nothing plays.
  static const none = MenuPlayback();

  factory MenuPlayback.of(SystemMediaSession session) {
    final info = session.active?.info;
    if (info == null) return none;
    final controls = session.active?.controls;
    return MenuPlayback(
      active: true,
      next: info.hasNext,
      // A film goes back to its start.
      previous:
          info.hasPrevious ||
          info.kind == MediaSessionKind.video && info.seekable,
      seek: session.canSeek,
      audio: controls?.openAudio != null,
      subtitles: controls?.openSubtitles != null,
      volume: controls?.changeVolume != null,
    );
  }

  /// Something plays or is paused.
  final bool active;
  final bool next;
  final bool previous;
  final bool seek;
  final bool audio;
  final bool subtitles;
  final bool volume;

  List<bool> get _all => [
    active,
    next,
    previous,
    seek,
    audio,
    subtitles,
    volume,
  ];

  @override
  bool operator ==(Object other) =>
      other is MenuPlayback && listEquals(other._all, _all);

  @override
  int get hashCode => Object.hashAll(_all);
}

/// Which menu of the system a top menu is: iPadOS has its own app, File,
/// View and Help menus, and ours go into them.
enum AppMenuRole { app, file, view, playback, window, help }

/// A top menu that says its [role] to the platform (macOS does not ask).
class AppMenu extends PlatformMenu {
  const AppMenu({
    required this.role,
    required super.label,
    required super.menus,
  });

  final AppMenuRole role;

  @override
  Iterable<Map<String, Object?>> toChannelRepresentation(
    PlatformMenuDelegate delegate, {
    required MenuItemSerializableIdGenerator getId,
  }) => [
    {...PlatformMenu.serialize(this, delegate, getId), 'role': role.name},
  ];
}

/// ⌘1…⌘7 for the sections, in sidebar order; a hidden section keeps its
/// number free.
const kSectionShortcuts = <Section, LogicalKeyboardKey>{
  Section.home: LogicalKeyboardKey.digit1,
  Section.movies: LogicalKeyboardKey.digit2,
  Section.shows: LogicalKeyboardKey.digit3,
  Section.music: LogicalKeyboardKey.digit4,
  Section.audiobooks: LogicalKeyboardKey.digit5,
  Section.personal: LogicalKeyboardKey.digit6,
  Section.twitch: LogicalKeyboardKey.digit7,
};

/// A group of the system's own items, those the platform has.
List<PlatformMenuItem> _system(List<PlatformProvidedMenuItemType> types) {
  final members = [
    for (final t in types)
      if (PlatformProvidedMenuItem.hasMenu(t))
        PlatformProvidedMenuItem(type: t),
  ];
  return [if (members.isNotEmpty) PlatformMenuItemGroup(members: members)];
}

const _typed = SelectionChangedCause.keyboard;

SingleActivator _cmd(
  LogicalKeyboardKey key, {
  bool alt = false,
  bool shift = false,
}) => SingleActivator(key, meta: true, alt: alt, shift: shift);

/// The menus of the menu bar. [sections] are those of the navigation now;
/// with [enabled] false (no shell yet) the app's own items are disabled.
/// Without [recents] there is no «Open Recent» (UI-079).
/// [covered]: the shell is under the player or a dialog, so its sections
/// are off; the track panels need the player there.
List<PlatformMenuItem> buildAppMenus({
  required AppLocalizations l,
  required AppMenuActions actions,
  required List<Section> sections,
  List<RecentFile>? recents,
  bool enabled = true,
  bool covered = false,
  MenuPlayback playback = MenuPlayback.none,
}) {
  // The system of an iPad closes windows, fills the screen and sets the
  // volume itself, and there is no TV mode.
  final ios = defaultTargetPlatform == TargetPlatform.iOS;
  final p = playback;
  VoidCallback? on(VoidCallback f) => enabled && !covered ? f : null;
  final panels = enabled && covered;
  bool shown(Section s) => sections.contains(s);
  SingleActivator key(Section s) => _cmd(kSectionShortcuts[s]!);
  VoidCallback? open(Section s) => on(() => actions.openSection(s));
  return [
    AppMenu(
      role: AppMenuRole.app,
      label: kAppName,
      menus: [
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuAbout(kAppName),
              onSelected: on(actions.openAbout),
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuSettings,
              shortcut: _cmd(LogicalKeyboardKey.comma),
              onSelected: on(actions.openSettings),
            ),
          ],
        ),
        ..._system([PlatformProvidedMenuItemType.servicesSubmenu]),
        ..._system([
          PlatformProvidedMenuItemType.hide,
          PlatformProvidedMenuItemType.hideOtherApplications,
          PlatformProvidedMenuItemType.showAllApplications,
        ]),
        ..._system([PlatformProvidedMenuItemType.quit]),
      ],
    ),
    AppMenu(
      role: AppMenuRole.file,
      label: l.menuFile,
      menus: [
        // The panel is the Mac's (macos/Runner/OpenFiles.swift).
        if (!ios)
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: l.menuOpen,
                shortcut: _cmd(LogicalKeyboardKey.keyO),
                onSelected: enabled ? actions.openFile : null,
              ),
              if (enabled && recents != null)
                PlatformMenu(
                  label: l.menuOpenRecent,
                  menus: [
                    if (recents.isNotEmpty)
                      PlatformMenuItemGroup(
                        members: [
                          for (final f in recents)
                            PlatformMenuItem(
                              label: f.name,
                              onSelected: () => actions.openRecent(f),
                            ),
                        ],
                      ),
                    PlatformMenuItem(
                      label: l.menuClearRecent,
                      onSelected: recents.isEmpty ? null : actions.clearRecent,
                    ),
                  ],
                ),
            ],
          ),
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuSources,
              shortcut: _cmd(LogicalKeyboardKey.keyO, shift: true),
              onSelected: on(actions.openSources),
            ),
            PlatformMenuItem(
              label: l.menuSearch,
              shortcut: _cmd(LogicalKeyboardKey.keyF),
              onSelected: on(actions.search),
            ),
          ],
        ),
        if (!ios)
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: l.menuCloseWindow,
                shortcut: _cmd(LogicalKeyboardKey.keyW),
                onSelected: actions.closeWindow,
              ),
            ],
          ),
      ],
    ),
    // BUG-273: on a real Mac the text fields do not get ⌘A, ⌘C and the
    // rest by themselves; the standard Edit menu brings them there.
    // iPadOS has its own Edit menu.
    if (!ios)
      PlatformMenu(
        label: l.menuEdit,
        menus: [
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: l.menuUndo,
                shortcut: _cmd(LogicalKeyboardKey.keyZ),
                onSelectedIntent: const UndoTextIntent(_typed),
              ),
              PlatformMenuItem(
                label: l.menuRedo,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyZ,
                  meta: true,
                  shift: true,
                ),
                onSelectedIntent: const RedoTextIntent(_typed),
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: l.menuCut,
                shortcut: _cmd(LogicalKeyboardKey.keyX),
                onSelectedIntent: const CopySelectionTextIntent.cut(_typed),
              ),
              PlatformMenuItem(
                label: l.menuCopy,
                shortcut: _cmd(LogicalKeyboardKey.keyC),
                onSelectedIntent: CopySelectionTextIntent.copy,
              ),
              PlatformMenuItem(
                label: l.menuPaste,
                shortcut: _cmd(LogicalKeyboardKey.keyV),
                onSelectedIntent: const PasteTextIntent(_typed),
              ),
              PlatformMenuItem(
                label: l.menuSelectAll,
                shortcut: _cmd(LogicalKeyboardKey.keyA),
                onSelectedIntent: const SelectAllTextIntent(_typed),
              ),
            ],
          ),
        ],
      ),
    AppMenu(
      role: AppMenuRole.view,
      label: l.menuView,
      menus: [
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.navHome,
              shortcut: key(Section.home),
              onSelected: open(Section.home),
            ),
            PlatformMenuItem(
              label: l.navMovies,
              shortcut: key(Section.movies),
              onSelected: open(Section.movies),
            ),
            PlatformMenuItem(
              label: l.navShows,
              shortcut: key(Section.shows),
              onSelected: open(Section.shows),
            ),
            if (shown(Section.music))
              PlatformMenuItem(
                label: l.navMusic,
                shortcut: key(Section.music),
                onSelected: open(Section.music),
              ),
            if (shown(Section.audiobooks))
              PlatformMenuItem(
                label: l.navAudiobooks,
                shortcut: key(Section.audiobooks),
                onSelected: open(Section.audiobooks),
              ),
            if (shown(Section.personal))
              PlatformMenuItem(
                label: l.navPersonal,
                shortcut: key(Section.personal),
                onSelected: open(Section.personal),
              ),
            if (shown(Section.twitch))
              PlatformMenuItem(
                label: l.navTwitch,
                shortcut: key(Section.twitch),
                onSelected: open(Section.twitch),
              ),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuBack,
              shortcut: _cmd(LogicalKeyboardKey.bracketLeft),
              onSelected: enabled ? actions.back : null,
            ),
          ],
        ),
        if (!ios)
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: l.tvModeTitle,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyT,
                  meta: true,
                  shift: true,
                ),
                onSelected: enabled ? actions.toggleTvMode : null,
              ),
            ],
          ),
        ..._system([PlatformProvidedMenuItemType.toggleFullScreen]),
      ],
    ),
    AppMenu(
      role: AppMenuRole.playback,
      label: l.menuPlayback,
      menus: [
        PlatformMenuItemGroup(
          members: [
            // ⌘P, not Space: a menu key equivalent without ⌘ would take the
            // space from the search field. The player keeps Space itself.
            PlatformMenuItem(
              label: l.menuPlayPause,
              shortcut: _cmd(LogicalKeyboardKey.keyP),
              onSelected: p.active ? actions.togglePlay : null,
            ),
            PlatformMenuItem(
              label: l.menuStop,
              shortcut: _cmd(LogicalKeyboardKey.period),
              onSelected: p.active
                  ? () => actions.playback(MediaSessionCommand.stop)
                  : null,
            ),
          ],
        ),
        // ⌘J and ⌘L: the player's own J and L; ⌘ with an arrow moves the
        // caret in a text field.
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuSkipForward,
              shortcut: _cmd(LogicalKeyboardKey.keyL),
              onSelected: p.seek ? () => actions.seek(forward: true) : null,
            ),
            PlatformMenuItem(
              label: l.menuSkipBack,
              shortcut: _cmd(LogicalKeyboardKey.keyJ),
              onSelected: p.seek ? () => actions.seek(forward: false) : null,
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuNext,
              shortcut: _cmd(LogicalKeyboardKey.arrowRight, alt: true),
              onSelected: p.next
                  ? () => actions.playback(MediaSessionCommand.next)
                  : null,
            ),
            PlatformMenuItem(
              label: l.menuPrevious,
              shortcut: _cmd(LogicalKeyboardKey.arrowLeft, alt: true),
              onSelected: p.previous
                  ? () => actions.playback(MediaSessionCommand.previous)
                  : null,
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuAudio,
              shortcut: _cmd(LogicalKeyboardKey.keyA, alt: true),
              onSelected: panels && p.audio ? actions.openAudio : null,
            ),
            PlatformMenuItem(
              label: l.menuSubtitles,
              shortcut: _cmd(LogicalKeyboardKey.keyS, alt: true),
              onSelected: panels && p.subtitles ? actions.openSubtitles : null,
            ),
          ],
        ),
        if (!ios)
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: l.menuVolumeUp,
                shortcut: _cmd(LogicalKeyboardKey.arrowUp),
                onSelected: p.volume
                    ? () => actions.changeVolume(up: true)
                    : null,
              ),
              PlatformMenuItem(
                label: l.menuVolumeDown,
                shortcut: _cmd(LogicalKeyboardKey.arrowDown),
                onSelected: p.volume
                    ? () => actions.changeVolume(up: false)
                    : null,
              ),
              PlatformMenuItem(
                label: l.menuMute,
                shortcut: _cmd(LogicalKeyboardKey.arrowDown, alt: true),
                onSelected: p.volume ? actions.toggleMute : null,
              ),
            ],
          ),
      ],
    ),
    if (!ios)
      AppMenu(
        role: AppMenuRole.window,
        label: l.menuWindow,
        menus: [
          ..._system([
            PlatformProvidedMenuItemType.minimizeWindow,
            PlatformProvidedMenuItemType.zoomWindow,
          ]),
          ..._system([PlatformProvidedMenuItemType.arrangeWindowsInFront]),
        ],
      ),
    AppMenu(
      role: AppMenuRole.help,
      label: l.menuHelp,
      menus: [
        PlatformMenuItem(
          label: l.menuHelpGuide(kAppName),
          onSelected: actions.openHelp,
        ),
        PlatformMenuItem(
          label: l.menuReportIssue,
          onSelected: actions.reportIssue,
        ),
      ],
    ),
  ];
}

SingleActivator _ctrl(LogicalKeyboardKey key) =>
    SingleActivator(key, control: true);

/// The menu's shortcuts with Ctrl, for Windows and Linux (no menu bar
/// there). Only the shown [sections] get their number. Playback, Back and
/// Close stay with the player's keys, Esc and the window: Ctrl+P is print,
/// Alt+← moves the caret in a text field, Ctrl+W/Alt+F4 belong to the
/// window manager. Of [os]'s own: F11 fullscreen on both (macOS has ⌃⌘F in
/// View), Ctrl+Q quit on Linux (GNOME and KDE apps; Windows has Alt+F4).
Map<ShortcutActivator, VoidCallback> buildDesktopShortcuts({
  required AppMenuActions actions,
  required List<Section> sections,
  DesktopOs os = DesktopOs.windows,
}) => {
  for (final MapEntry(key: s, value: k) in kSectionShortcuts.entries)
    if (sections.contains(s)) _ctrl(k): () => actions.openSection(s),
  _ctrl(LogicalKeyboardKey.keyF): actions.search,
  _ctrl(LogicalKeyboardKey.comma): actions.openSettings,
  _ctrl(LogicalKeyboardKey.keyO): actions.openSources,
  const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true):
      actions.toggleTvMode,
  if (os != DesktopOs.macos)
    const SingleActivator(LogicalKeyboardKey.f11): actions.toggleFullscreen,
  if (os == DesktopOs.linux) _ctrl(LogicalKeyboardKey.keyQ): actions.quit,
};

/// The menu bar over the app (macOS and iPadOS; elsewhere [child] as is, with
/// the Ctrl shortcuts on Windows and Linux). With either, the mouse's Back
/// button is Back (not on TV, phones and tablets: Android turns it into
/// the system Back itself).
class AppMenuBar extends StatelessWidget {
  const AppMenuBar({
    super.key,
    required this.child,
    this.enabled,
    this.actions,
    this.model,
    this.shortcuts,
    this.os,
    this.session,
  });

  final Widget child;

  /// Defaults to macOS and iOS.
  final bool? enabled;

  /// What plays; defaults to the app's session.
  final SystemMediaSession? session;

  /// The Ctrl shortcuts without a menu bar; defaults to Windows and Linux.
  final bool? shortcuts;
  final AppMenuActions? actions;
  final AppMenuModel? model;

  /// Whose keys the Ctrl shortcuts follow; defaults to [currentDesktopOs]
  /// (Windows when that is none, as in tests).
  final DesktopOs? os;

  @override
  Widget build(BuildContext context) {
    final menuBar = enabled ?? appMenuPlatform;
    final keys = !menuBar && (shortcuts ?? desktopShortcutsPlatform);
    if (!menuBar && !keys) return child;
    final m = model ?? AppMenuModel.instance;
    final a = actions ?? ShellMenuActions(m, session: session);
    return _MouseBack(
      model: m,
      actions: a,
      child: keys
          ? _keys(m, a)
          : _MenuPlaybackScope(
              session: session ?? SystemMediaSession.instance,
              child: _menuBar(m, a),
            ),
    );
  }

  Widget _keys(AppMenuModel m, AppMenuActions a) {
    final desktop = os ?? currentDesktopOs ?? DesktopOs.windows;
    // Before there is a shell (onboarding, profile picker) the keys do
    // nothing, as the menu items are disabled then.
    return ListenableBuilder(
      listenable: m,
      builder: (context, child) => CallbackShortcuts(
        bindings: m.shell == null
            ? const {}
            : buildDesktopShortcuts(
                actions: a,
                sections: m.sections,
                os: desktop,
              ),
        child: child!,
      ),
      child: child,
    );
  }

  Widget _menuBar(AppMenuModel m, AppMenuActions a) {
    final recents = OpenRecent.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([m, recents]),
      builder: (context, child) => PlatformMenuBar(
        menus: buildAppMenus(
          l: context.l10n,
          actions: a,
          sections: m.sections,
          recents: recents.files,
          enabled: m.shell != null,
          covered: m.covered,
          playback: _MenuPlaybackState.of(context),
        ),
        child: child!,
      ),
      child: child,
    );
  }
}

/// The mouse's Back button (X1 on Windows, button 8 on Linux, button 4 on
/// macOS) is Back, as in a browser or a file manager; before there is a
/// shell it does nothing, as the keys.
class _MouseBack extends StatelessWidget {
  const _MouseBack({
    required this.model,
    required this.actions,
    required this.child,
  });

  final AppMenuModel model;
  final AppMenuActions actions;
  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (e) {
      if (e.kind != PointerDeviceKind.mouse) return;
      if (e.buttons & kBackMouseButton == 0) return;
      if (model.shell == null) return;
      actions.back();
    },
    child: child,
  );
}

/// Keeps the [MenuPlayback] of the menus: they are sent to the system again
/// only when an item turns on or off, not on every tick of the player.
class _MenuPlaybackScope extends StatefulWidget {
  const _MenuPlaybackScope({required this.session, required this.child});

  final SystemMediaSession session;
  final Widget child;

  @override
  State<_MenuPlaybackScope> createState() => _MenuPlaybackScopeState();
}

class _MenuPlaybackScopeState extends State<_MenuPlaybackScope> {
  late MenuPlayback _playback = MenuPlayback.of(widget.session);

  /// The delegate of the framework while ours is in its place (iOS).
  PlatformMenuDelegate? _framework;

  @override
  void initState() {
    super.initState();
    // Before the PlatformMenuBar below asks for it.
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final binding = WidgetsBinding.instance;
      _framework = binding.platformMenuDelegate;
      binding.platformMenuDelegate = DefaultPlatformMenuDelegate(
        channel: kIosMenuChannel,
      );
    }
    widget.session.changes.addListener(_sync);
  }

  @override
  void didUpdateWidget(_MenuPlaybackScope old) {
    super.didUpdateWidget(old);
    if (identical(old.session, widget.session)) return;
    old.session.changes.removeListener(_sync);
    widget.session.changes.addListener(_sync);
    _playback = MenuPlayback.of(widget.session);
  }

  @override
  void dispose() {
    widget.session.changes.removeListener(_sync);
    if (_framework case final delegate?) {
      WidgetsBinding.instance.platformMenuDelegate = delegate;
    }
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    final now = MenuPlayback.of(widget.session);
    if (now != _playback) setState(() => _playback = now);
  }

  @override
  Widget build(BuildContext context) =>
      _MenuPlaybackState(playback: _playback, child: widget.child);
}

class _MenuPlaybackState extends InheritedWidget {
  const _MenuPlaybackState({required this.playback, required super.child});

  final MenuPlayback playback;

  static MenuPlayback of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_MenuPlaybackState>()
          ?.playback ??
      MenuPlayback.none;

  @override
  bool updateShouldNotify(_MenuPlaybackState old) => playback != old.playback;
}
