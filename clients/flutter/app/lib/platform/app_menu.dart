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

const _windowChannel = MethodChannel('app.kinolune/window');

/// Help: the project's README; problems: a new issue.
const kHelpUrl = '$kRepoUrl#readme';
const kReportIssueUrl = '$kRepoUrl/issues/new/choose';

/// Whether this build shows the macOS menu bar.
bool get appMenuPlatform => !kIsWeb && Platform.isMacOS;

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

  AppShellState? get shell => _shell;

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

  /// Cancelable: the app may still save its state as on closing the window.
  /// Tests replace it (the test binding never exits).
  @visibleForTesting
  static Future<void> Function() quitApp = () =>
      ServicesBinding.instance.exitApplication(AppExitType.cancelable);

  @override
  void playback(MediaSessionCommand command) => _session.send(command);

  @override
  void togglePlay() => _session.togglePlay();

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
List<PlatformMenuItem> buildAppMenus({
  required AppLocalizations l,
  required AppMenuActions actions,
  required List<Section> sections,
  List<RecentFile>? recents,
  bool enabled = true,
}) {
  VoidCallback? on(VoidCallback f) => enabled ? f : null;
  bool shown(Section s) => sections.contains(s);
  SingleActivator key(Section s) => _cmd(kSectionShortcuts[s]!);
  VoidCallback? open(Section s) => on(() => actions.openSection(s));
  return [
    PlatformMenu(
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
    PlatformMenu(
      label: l.menuFile,
      menus: [
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuOpen,
              shortcut: _cmd(LogicalKeyboardKey.keyO),
              onSelected: on(actions.openFile),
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
    PlatformMenu(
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
              onSelected: on(actions.back),
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.tvModeTitle,
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyT,
                meta: true,
                shift: true,
              ),
              onSelected: on(actions.toggleTvMode),
            ),
          ],
        ),
        ..._system([PlatformProvidedMenuItemType.toggleFullScreen]),
      ],
    ),
    PlatformMenu(
      label: l.menuPlayback,
      menus: [
        PlatformMenuItemGroup(
          members: [
            // ⌘P, not Space: a menu key equivalent without ⌘ would take the
            // space from the search field. The player keeps Space itself.
            PlatformMenuItem(
              label: l.menuPlayPause,
              shortcut: _cmd(LogicalKeyboardKey.keyP),
              onSelected: actions.togglePlay,
            ),
            PlatformMenuItem(
              label: l.menuStop,
              shortcut: _cmd(LogicalKeyboardKey.period),
              onSelected: () => actions.playback(MediaSessionCommand.stop),
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: [
            PlatformMenuItem(
              label: l.menuNext,
              shortcut: _cmd(LogicalKeyboardKey.arrowRight, alt: true),
              onSelected: () => actions.playback(MediaSessionCommand.next),
            ),
            PlatformMenuItem(
              label: l.menuPrevious,
              shortcut: _cmd(LogicalKeyboardKey.arrowLeft, alt: true),
              onSelected: () => actions.playback(MediaSessionCommand.previous),
            ),
          ],
        ),
      ],
    ),
    PlatformMenu(
      label: l.menuWindow,
      menus: [
        ..._system([
          PlatformProvidedMenuItemType.minimizeWindow,
          PlatformProvidedMenuItemType.zoomWindow,
        ]),
        ..._system([PlatformProvidedMenuItemType.arrangeWindowsInFront]),
      ],
    ),
    PlatformMenu(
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

/// The menu bar over the app (macOS only; elsewhere [child] as is, with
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
  });

  final Widget child;

  /// Defaults to macOS.
  final bool? enabled;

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
    final a = actions ?? ShellMenuActions(m);
    return _MouseBack(
      model: m,
      actions: a,
      child: keys ? _keys(m, a) : _menuBar(m, a),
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
