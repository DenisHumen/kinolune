// SPDX-License-Identifier: MPL-2.0
//
// UI-022: the macOS menu bar — its menus and standard shortcuts, the
// items wired to the shell and the playback session, and the menus as they
// reach the platform (`flutter/menu` is mocked: the test host is not macOS).
// Windows and Linux: the Ctrl keys, F11 and Ctrl+Q (Linux); every desktop:
// the mouse's Back button.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kBackMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_menu.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/open_recent.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/screens/about_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show MediaSessionInfo, MediaSessionKind, debugRunnerFullscreen;

import 'support/test_app.dart';

class _Recorder implements AppMenuActions {
  final calls = <String>[];

  @override
  void openSection(Section section) => calls.add('section:${section.name}');
  @override
  void openSettings() => calls.add('settings');
  @override
  void openAbout() => calls.add('about');
  @override
  void openSources() => calls.add('sources');
  @override
  void openFile() => calls.add('open');
  @override
  void openRecent(RecentFile file) => calls.add('recent:${file.path}');
  @override
  void clearRecent() => calls.add('clearRecent');
  @override
  void search() => calls.add('search');
  @override
  void back() => calls.add('back');
  @override
  void closeWindow() => calls.add('close');
  @override
  void toggleFullscreen() => calls.add('fullscreen');
  @override
  void toggleTvMode() => calls.add('tvMode');
  @override
  void quit() => calls.add('quit');
  @override
  void playback(MediaSessionCommand command) =>
      calls.add('playback:${command.name}');
  @override
  void togglePlay() => calls.add('toggle');
  @override
  void seek({required bool forward}) =>
      calls.add(forward ? 'seek:forward' : 'seek:back');
  @override
  void openAudio() => calls.add('audio');
  @override
  void openSubtitles() => calls.add('subtitles');
  @override
  void changeVolume({required bool up}) =>
      calls.add(up ? 'volume:up' : 'volume:down');
  @override
  void toggleMute() => calls.add('mute');
  @override
  void openHelp() => calls.add('help');
  @override
  void reportIssue() => calls.add('issue');
}

final _en = lookupAppLocalizations(const Locale('en'));

const _allSections = [
  Section.home,
  Section.movies,
  Section.shows,
  Section.music,
  Section.search,
  Section.settings,
];

/// A film that can do everything.
const _film = MenuPlayback(
  active: true,
  next: true,
  previous: true,
  seek: true,
  audio: true,
  subtitles: true,
  volume: true,
);

/// Every item of [menus] by label (groups flattened).
Map<String, PlatformMenuItem> _items(List<PlatformMenuItem> menus) {
  final out = <String, PlatformMenuItem>{};
  void walk(List<PlatformMenuItem> items) {
    for (final i in items) {
      switch (i) {
        case PlatformMenu(:final menus):
          out[i.label] = i;
          walk(menus);
        case PlatformMenuItemGroup(:final members):
          walk(members);
        case PlatformProvidedMenuItem():
          break;
        default:
          out[i.label] = i;
      }
    }
  }

  walk(menus);
  return out;
}

String _shortcut(PlatformMenuItem item) {
  final s = item.shortcut! as SingleActivator;
  return [
    if (s.control) '⌃',
    if (s.alt) '⌥',
    if (s.shift) '⇧',
    if (s.meta) '⌘',
    s.trigger.keyLabel,
  ].join();
}

/// Item labels of the menus as the platform got them, with their ids.
Map<String, int> _sentItems(Object? menus) {
  final out = <String, int>{};
  void walk(Object? node) {
    if (node is List) {
      for (final n in node) {
        walk(n);
      }
    } else if (node is Map) {
      final label = node['label'];
      final id = node['id'];
      if (label is String && id is int) out[label] = id;
      walk(node['children']);
      for (final v in node.values) {
        if (v is List) walk(v);
      }
    }
  }

  walk(menus);
  return out;
}

void main() {
  group('buildAppMenus', () {
    // The system's own items exist only on macOS.
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('Kinolune · File · Edit · View · Playback · Window · Help', () {
      final menus = buildAppMenus(
        l: _en,
        actions: _Recorder(),
        sections: _allSections,
      );
      expect(
        [for (final m in menus) m.label],
        ['Kinolune', 'File', 'Edit', 'View', 'Playback', 'Window', 'Help'],
      );
      // The system's own items: Services, Hide, Quit, Full Screen, Minimize.
      final provided = <PlatformProvidedMenuItemType>[];
      void walk(List<PlatformMenuItem> items) {
        for (final i in items) {
          if (i is PlatformProvidedMenuItem) provided.add(i.type);
          if (i is PlatformMenu) walk(i.menus);
          if (i is PlatformMenuItemGroup) walk(i.members);
        }
      }

      walk(menus);
      expect(
        provided,
        containsAll([
          PlatformProvidedMenuItemType.servicesSubmenu,
          PlatformProvidedMenuItemType.hide,
          PlatformProvidedMenuItemType.hideOtherApplications,
          PlatformProvidedMenuItemType.showAllApplications,
          PlatformProvidedMenuItemType.quit,
          PlatformProvidedMenuItemType.toggleFullScreen,
          PlatformProvidedMenuItemType.minimizeWindow,
          PlatformProvidedMenuItemType.zoomWindow,
          PlatformProvidedMenuItemType.arrangeWindowsInFront,
        ]),
      );
    });

    test('standard shortcuts', () {
      final items = _items(
        buildAppMenus(l: _en, actions: _Recorder(), sections: _allSections),
      );
      final expected = {
        'Settings…': '⌘,',
        'Open…': '⌘O',
        'Sources…': '⇧⌘O',
        'Search': '⌘F',
        'Close Window': '⌘W',
        'Undo': '⌘Z',
        'Redo': '⇧⌘Z',
        'Cut': '⌘X',
        'Copy': '⌘C',
        'Paste': '⌘V',
        'Select All': '⌘A',
        'Home': '⌘1',
        'Movies': '⌘2',
        'TV Shows': '⌘3',
        'Music': '⌘4',
        'Back': '⌘[',
        'Play/Pause': '⌘P',
        'Stop': '⌘.',
        'Next': '⌥⌘Arrow Right',
        'Previous': '⌥⌘Arrow Left',
        'Skip Forward': '⌘L',
        'Skip Back': '⌘J',
        'Audio': '⌥⌘A',
        'Subtitles': '⌥⌘S',
        'Volume Up': '⌘Arrow Up',
        'Volume Down': '⌘Arrow Down',
        'Mute': '⌥⌘Arrow Down',
      };
      for (final MapEntry(:key, :value) in expected.entries) {
        expect(_shortcut(items[key]!), value, reason: key);
      }
      expect(items['About Kinolune']!.shortcut, isNull);
    });

    test('hidden sections are not in View, shown ones are', () {
      List<String> view(List<Section> sections) {
        final menus = buildAppMenus(
          l: _en,
          actions: _Recorder(),
          sections: sections,
        );
        return _items((_items(menus)['View']! as PlatformMenu).menus).keys
            .where((k) => k != 'Back' && k != 'TV mode')
            .toList();
      }

      expect(view(_allSections), ['Home', 'Movies', 'TV Shows', 'Music']);
      expect(view([..._allSections, Section.twitch, Section.personal]), [
        'Home',
        'Movies',
        'TV Shows',
        'Music',
        'Personal',
        'Streams',
      ]);
    });

    test('every item calls its action', () {
      final r = _Recorder();
      Map<String, PlatformMenuItem> items({required bool covered}) => _items(
        buildAppMenus(
          l: _en,
          actions: r,
          sections: [..._allSections, Section.twitch],
          covered: covered,
          playback: _film,
        ),
      );
      final shell = items(covered: false);
      final player = items(covered: true);
      for (final label in [
        'About Kinolune',
        'Settings…',
        'Open…',
        'Sources…',
        'Search',
        'Close Window',
        'Movies',
        'Streams',
        'Back',
        'Play/Pause',
        'Stop',
        'Next',
        'Previous',
        'Skip Forward',
        'Skip Back',
        'Audio',
        'Subtitles',
        'Volume Up',
        'Volume Down',
        'Mute',
        'Kinolune Help',
        'Report a Problem…',
      ]) {
        // The panels of the tracks need the player on top.
        final tracks = label == 'Audio' || label == 'Subtitles';
        (tracks ? player : shell)[label]!.onSelected!();
      }
      expect(r.calls, [
        'about',
        'settings',
        'open',
        'sources',
        'search',
        'close',
        'section:movies',
        'section:twitch',
        'back',
        'toggle',
        'playback:stop',
        'playback:next',
        'playback:previous',
        'seek:forward',
        'seek:back',
        'audio',
        'subtitles',
        'volume:up',
        'volume:down',
        'mute',
        'help',
        'issue',
      ]);
    });

    test('Open Recent: the files, then Clear Menu (UI-079)', () {
      final r = _Recorder();
      Map<String, PlatformMenuItem> menu(List<RecentFile>? recents) => _items(
        buildAppMenus(
          l: _en,
          actions: r,
          sections: _allSections,
          recents: recents,
        ),
      );
      final items = menu(const [
        RecentFile('/b/two.mkv', 'two.mkv'),
        RecentFile('/a/one.mkv', 'one.mkv'),
      ]);
      expect(_items((items['Open Recent']! as PlatformMenu).menus).keys, [
        'two.mkv',
        'one.mkv',
        'Clear Menu',
      ]);
      items['one.mkv']!.onSelected!();
      items['Clear Menu']!.onSelected!();
      expect(r.calls, ['recent:/a/one.mkv', 'clearRecent']);
      // Nothing to clear; a private profile has no such menu at all.
      expect(menu(const [])['Clear Menu']!.onSelected, isNull);
      expect(menu(null), isNot(contains('Open Recent')));
    });

    test('without a shell the app items are off, the window ones not', () {
      final items = _items(
        buildAppMenus(
          l: _en,
          actions: _Recorder(),
          sections: const [],
          enabled: false,
        ),
      );
      expect(items['Settings…']!.onSelected, isNull);
      expect(items['Home']!.onSelected, isNull);
      expect(items['Close Window']!.onSelected, isNotNull);
      expect(items['Play/Pause']!.onSelected, isNull);
    });

    test('what cannot run is greyed out (UI-081)', () {
      Set<String> off(MenuPlayback playback, {bool covered = false}) => {
        for (final MapEntry(:key, :value) in _items(
          buildAppMenus(
            l: _en,
            actions: _Recorder(),
            sections: _allSections,
            covered: covered,
            playback: playback,
          ),
        ).entries)
          if (value is! PlatformMenu &&
              value.onSelected == null &&
              value.onSelectedIntent == null)
            key,
      };
      const playback = {
        'Play/Pause',
        'Stop',
        'Next',
        'Previous',
        'Skip Forward',
        'Skip Back',
        'Audio',
        'Subtitles',
        'Volume Up',
        'Volume Down',
        'Mute',
      };
      expect(off(MenuPlayback.none), playback);
      // Over the shell: its pages cannot be seen, Back closes the player.
      expect(off(_film, covered: true), {
        'About Kinolune',
        'Settings…',
        'Sources…',
        'Search',
        'Home',
        'Movies',
        'TV Shows',
        'Music',
      });
      // In the corner of the shell (TWI-051) the player has no panels.
      expect(off(_film), {'Audio', 'Subtitles'});
    });
  });

  group('iPad (UI-081)', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('the menus of the Mac without what the system does itself', () {
      final menus = buildAppMenus(
        l: _en,
        actions: _Recorder(),
        sections: _allSections,
        playback: _film,
      );
      expect(
        [for (final m in menus) (m as AppMenu).role],
        [
          AppMenuRole.app,
          AppMenuRole.file,
          AppMenuRole.view,
          AppMenuRole.playback,
          AppMenuRole.help,
        ],
      );
      final items = _items(menus);
      for (final label in [
        'Close Window',
        'TV mode',
        'Volume Up',
        'Volume Down',
        'Mute',
      ]) {
        expect(items, isNot(contains(label)));
      }
      expect(_shortcut(items['Search']!), '⌘F');
      expect(_shortcut(items['Play/Pause']!), '⌘P');
    });
  });

  group('MenuPlayback', () {
    MediaSessionInfo info(
      MediaSessionKind kind, {
      bool next = false,
      Duration duration = const Duration(minutes: 3),
    }) => MediaSessionInfo(
      kind: kind,
      title: 'Harbor Lights',
      duration: duration,
      hasNext: next,
      playing: true,
    );

    test('nothing, a song, a film, a live stream', () {
      final session = SystemMediaSession(enabled: false);
      expect(MenuPlayback.of(session), MenuPlayback.none);

      final song = session.claim((_, _) {})
        ..update(info(MediaSessionKind.music, next: true));
      expect(
        MenuPlayback.of(session),
        const MenuPlayback(active: true, next: true, seek: true),
      );
      song.release();

      final film = session.claim(
        (_, _) {},
        controls: MediaSessionControls(
          openAudio: () {},
          openSubtitles: () {},
          changeVolume: (_) {},
        ),
      )..update(info(MediaSessionKind.video));
      expect(
        MenuPlayback.of(session),
        const MenuPlayback(
          active: true,
          previous: true,
          seek: true,
          audio: true,
          subtitles: true,
          volume: true,
        ),
      );
      film.release();

      session
          .claim((_, _) {})
          .update(info(MediaSessionKind.live, duration: Duration.zero));
      expect(MenuPlayback.of(session), const MenuPlayback(active: true));
    });
  });

  group('ShellMenuActions', () {
    testWidgets('acts on the shell', (t) async {
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(testApp(await demoServices()));
      await settle(t);
      final model = AppMenuModel.instance;
      final shell = t.state<AppShellState>(find.byType(AppShell));
      expect(model.shell, same(shell));
      expect(model.sections, shell.menuSections);
      final actions = ShellMenuActions(model);

      actions.openSection(Section.movies);
      await settle(t);
      expect(shell.section, Section.movies);

      actions.search();
      await settle(t);
      expect(shell.section, Section.search);

      actions.openAbout();
      await settle(t);
      expect(shell.section, Section.settings);
      expect(find.byType(AboutScreen), findsOneWidget);

      actions.back();
      await settle(t);
      expect(find.byType(AboutScreen), findsNothing);

      actions.openSources();
      await settle(t);
      expect(find.byType(SourcesScreen), findsOneWidget);
    });

    testWidgets('the menus know what is over the shell (UI-081)', (t) async {
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(testApp(await demoServices()));
      await settle(t);
      final model = AppMenuModel.instance;
      final shell = t.state<AppShellState>(find.byType(AppShell));
      expect(model.covered, isFalse);

      unawaited(
        showDialog<void>(
          context: shell.context,
          builder: (_) => const Dialog(child: Text('over the shell')),
        ),
      );
      await settle(t);
      expect(model.covered, isTrue);
      ShellMenuActions(model).back();
      await settle(t);
      expect(find.text('over the shell'), findsNothing);
      expect(model.covered, isFalse);

      // A page of a section is in the shell, not over it.
      ShellMenuActions(model).openAbout();
      await settle(t);
      expect(model.covered, isFalse);
    });

    testWidgets('under App Lock the keys do not reach the app (UI-081)', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final prefs = MemoryPreferences()
        ..values[Preferences.profilesPickerOnStart] = 'false'
        ..values[Preferences.profilesAppLock] = 'true';
      final services = await demoServices(
        preferences: prefs,
        profiles: FakeProfiles.demo(),
      );
      await t.pumpWidget(
        KinoluneApp(
          services: services,
          formFactor: FormFactor.desktop,
          menuBar: false,
          shortcuts: true,
        ),
      );
      await settle(t);
      final model = AppMenuModel.instance;
      final shell = t.state<AppShellState>(
        find.byType(AppShell, skipOffstage: false),
      );
      expect(services.profileControl.locked, isTrue);
      expect(model.shell, isNull);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.digit2);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(t);
      expect(shell.section, Section.home);

      expect(await services.profileControl.unlockApp('1234'), PinCheck.ok);
      await settle(t);
      expect(model.shell, same(t.state<AppShellState>(find.byType(AppShell))));
    });

    test('playback goes to what plays now', () {
      final session = SystemMediaSession(enabled: false);
      final actions = ShellMenuActions(AppMenuModel(), session: session);
      final got = <MediaSessionCommand>[];
      final claim = session.claim((c, _) => got.add(c));
      // Nothing plays yet: Play/Pause plays.
      actions.togglePlay();
      claim.update(
        const MediaSessionInfo(
          kind: MediaSessionKind.video,
          title: 'Harbor Lights',
          playing: true,
        ),
      );
      actions.togglePlay();
      actions.playback(MediaSessionCommand.next);
      expect(got, [
        MediaSessionCommand.play,
        MediaSessionCommand.pause,
        MediaSessionCommand.next,
      ]);
      claim.release();
      // Nothing plays: the items do nothing.
      actions.togglePlay();
      expect(got, hasLength(3));
    });
  });

  testWidgets('the menu bar reaches the platform and its items work', (
    t,
  ) async {
    final sent = <Object?>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.menu,
      (call) async {
        if (call.method == 'Menu.setMenus') sent.add(call.arguments);
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.menu,
        null,
      ),
    );
    setSurface(t, const Size(1280, 800));
    final services = await demoServices();
    await t.pumpWidget(
      KinoluneApp(
        services: services,
        formFactor: FormFactor.desktop,
        menuBar: true,
      ),
    );
    await settle(t);
    expect(sent, isNotEmpty);
    final items = _sentItems(sent.last);
    for (final label in [
      'Kinolune',
      'File',
      'View',
      'Playback',
      'Window',
      'Help',
      'Settings…',
      'Movies',
    ]) {
      expect(items, contains(label));
    }

    // The user picks View → Movies.
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.menu.name,
      SystemChannels.menu.codec.encodeMethodCall(
        MethodCall('Menu.selectedCallback', items['Movies']),
      ),
      (_) {},
    );
    await settle(t);
    expect(
      t.state<AppShellState>(find.byType(AppShell)).section,
      Section.movies,
    );

    // Switching Streams on adds it to View.
    await services.setShowTwitch(true);
    await settle(t);
    expect(_sentItems(sent.last), contains('Streams'));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('on an iPad the menus go over our channel, again only when an '
      'item turns on or off', (t) async {
    final sent = <Object?>[];
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(kIosMenuChannel, (call) async {
      if (call.method == 'Menu.setMenus') sent.add(call.arguments);
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(kIosMenuChannel, null));
    final framework = t.binding.platformMenuDelegate;
    final session = SystemMediaSession(enabled: false);
    final actions = _Recorder();
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: kLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AppMenuBar(
          enabled: true,
          model: AppMenuModel(),
          actions: actions,
          session: session,
          child: const SizedBox(),
        ),
      ),
    );
    await t.pump();
    final menus = (sent.last! as Map)['0'] as List;
    expect(
      [for (final menu in menus) (menu as Map)['role']],
      ['app', 'file', 'view', 'playback', 'help'],
    );

    final before = sent.length;
    final claim = session.claim((_, _) {});
    MediaSessionInfo at(int seconds) => MediaSessionInfo(
      kind: MediaSessionKind.video,
      title: 'Harbor Lights',
      duration: const Duration(minutes: 90),
      position: Duration(seconds: seconds),
      playing: true,
    );
    claim.update(at(0));
    await t.pump();
    await t.pump();
    expect(sent, hasLength(before + 1));
    claim.update(at(30));
    await t.pump();
    await t.pump();
    expect(sent, hasLength(before + 1), reason: 'only the playhead moved');

    await m.handlePlatformMessage(
      kIosMenuChannel.name,
      kIosMenuChannel.codec.encodeMethodCall(
        MethodCall(
          'Menu.selectedCallback',
          _sentItems(sent.last)['Play/Pause'],
        ),
      ),
      (_) {},
    );
    expect(actions.calls, ['toggle']);

    claim.release();
    await t.pumpWidget(const SizedBox());
    expect(t.binding.platformMenuDelegate, same(framework));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Edit works on the text field in focus (BUG-273)', (t) async {
    final sent = <Object?>[];
    String? clipboard;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.menu, (call) async {
      if (call.method == 'Menu.setMenus') sent.add(call.arguments);
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          clipboard = (call.arguments as Map)['text'] as String?;
        case 'Clipboard.getData':
          return {'text': clipboard};
        case 'Clipboard.hasStrings':
          return {'value': clipboard != null};
      }
      return null;
    });
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(SystemChannels.menu, null)
        ..setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final text = TextEditingController(text: 'nas.local');
    addTearDown(text.dispose);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: PlatformMenuBar(
          menus: buildAppMenus(
            l: _en,
            actions: _Recorder(),
            sections: const [],
            enabled: false,
          ),
          child: Scaffold(body: TextField(controller: text)),
        ),
      ),
    );
    final items = _sentItems(sent.last);
    Future<void> pick(String label) async {
      await messenger.handlePlatformMessage(
        SystemChannels.menu.name,
        SystemChannels.menu.codec.encodeMethodCall(
          MethodCall('Menu.selectedCallback', items[label]),
        ),
        (_) {},
      );
      await t.pump(const Duration(seconds: 1));
    }

    // Nothing in focus: nothing happens.
    await pick('Select All');
    expect(text.text, 'nas.local');

    await t.tap(find.byType(TextField));
    await t.pump(const Duration(seconds: 1));
    await pick('Select All');
    expect(text.selection.textInside(text.text), 'nas.local');
    await pick('Copy');
    expect(clipboard, 'nas.local');
    await pick('Cut');
    expect(text.text, isEmpty);
    await pick('Undo');
    expect(text.text, 'nas.local');
    await pick('Redo');
    expect(text.text, isEmpty);
    await pick('Paste');
    await pick('Paste');
    expect(text.text, 'nas.localnas.local');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  group('Ctrl shortcuts (Windows, Linux)', () {
    String label(ShortcutActivator a) {
      final s = a as SingleActivator;
      // F11 is F11 alone, as everywhere on Windows and Linux.
      expect(s.control, s.trigger != LogicalKeyboardKey.f11);
      // TV-005: the TV mode is the only one with Shift.
      expect(s.shift, s.trigger == LogicalKeyboardKey.keyT);
      expect(s.meta || s.alt, isFalse);
      return s.trigger.keyLabel;
    }

    test('the menu shortcuts with Ctrl; hidden sections keep their number '
        'free', () {
      final actions = _Recorder();
      final keys = buildDesktopShortcuts(
        actions: actions,
        sections: _allSections,
      );
      expect(keys.keys.map(label).toSet(), {
        '1',
        '2',
        '3',
        '4',
        'F',
        ',',
        'O',
        'T',
        'F11',
      });
      for (final entry in keys.entries) {
        entry.value();
      }
      expect(actions.calls, [
        'section:home',
        'section:movies',
        'section:shows',
        'section:music',
        'search',
        'settings',
        'sources',
        'tvMode',
        'fullscreen',
      ]);

      final all = buildDesktopShortcuts(
        actions: _Recorder(),
        sections: const [...Section.values],
      );
      expect(all.keys.map(label), containsAll(['5', '6', '7']));
    });

    testWidgets('Ctrl+2, Ctrl+F, Ctrl+, and Ctrl+O act on the shell', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(
        KinoluneApp(
          services: await demoServices(),
          formFactor: FormFactor.desktop,
          menuBar: false,
          shortcuts: true,
        ),
      );
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));

      Future<void> ctrl(LogicalKeyboardKey key) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(key);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(t);
      }

      await ctrl(LogicalKeyboardKey.digit2);
      expect(shell.section, Section.movies);
      await ctrl(LogicalKeyboardKey.keyF);
      expect(shell.section, Section.search);
      await ctrl(LogicalKeyboardKey.comma);
      expect(shell.section, Section.settings);
      await ctrl(LogicalKeyboardKey.keyO);
      expect(find.byType(SourcesScreen), findsOneWidget);
      // Streams are off: Ctrl+7 does nothing.
      await ctrl(LogicalKeyboardKey.digit1);
      expect(shell.section, Section.home);
      await ctrl(LogicalKeyboardKey.digit7);
      expect(shell.section, Section.home);
    });

    testWidgets('not on TV: the remote has no Ctrl', (t) async {
      setSurface(t, const Size(1280, 720));
      await t.pumpWidget(
        KinoluneApp(
          services: await demoServices(),
          formFactor: FormFactor.tv,
          menuBar: false,
          shortcuts: true,
        ),
      );
      await settle(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.digit2);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(t);
      expect(
        t.state<AppShellState>(find.byType(AppShell)).section,
        Section.home,
      );
    });

    test('each system its own keys: F11 on Windows and Linux, Ctrl+Q on '
        'Linux only', () {
      Set<String> labels(DesktopOs os) => buildDesktopShortcuts(
        actions: _Recorder(),
        sections: _allSections,
        os: os,
      ).keys.map(label).toSet();
      expect(labels(DesktopOs.windows), contains('F11'));
      expect(labels(DesktopOs.windows), isNot(contains('Q')));
      expect(labels(DesktopOs.linux), containsAll(['F11', 'Q']));
      // macOS: ⌃⌘F and ⌘Q are the menu bar's (system items).
      expect(labels(DesktopOs.macos), isNot(contains('F11')));
      expect(labels(DesktopOs.macos), isNot(contains('Q')));

      final actions = _Recorder();
      buildDesktopShortcuts(
            actions: actions,
            sections: _allSections,
            os: DesktopOs.linux,
          ).entries
          .singleWhere(
            (e) =>
                (e.key as SingleActivator).trigger == LogicalKeyboardKey.keyQ,
          )
          .value();
      expect(actions.calls, ['quit']);
    });
  });

  group('per desktop (UI-022)', () {
    DesktopOs osOf(TargetPlatform p) => switch (p) {
      TargetPlatform.macOS => DesktopOs.macos,
      TargetPlatform.linux => DesktopOs.linux,
      _ => DesktopOs.windows,
    };

    /// The app as on [os]: the menu bar on macOS, Ctrl keys elsewhere.
    Future<List<MethodCall>> pumpDesktop(WidgetTester t, DesktopOs os) async {
      final calls = <MethodCall>[];
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(SystemChannels.menu, (_) async => null);
      const mkv = MethodChannel('com.alexmercerind/media_kit_video');
      m.setMockMethodCallHandler(mkv, (c) async {
        calls.add(c);
        return null;
      });
      // Windows and Linux, whatever computer the test runs on.
      debugRunnerFullscreen = false;
      final quit = ShellMenuActions.quitApp;
      ShellMenuActions.quitApp = () async =>
          calls.add(const MethodCall('System.exitApplication'));
      addTearDown(() {
        ShellMenuActions.quitApp = quit;
        debugRunnerFullscreen = null;
        m.setMockMethodCallHandler(SystemChannels.menu, null);
        m.setMockMethodCallHandler(mkv, null);
      });
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(
        KinoluneApp(
          services: await demoServices(),
          formFactor: FormFactor.desktop,
          menuBar: os == DesktopOs.macos,
          shortcuts: os != DesktopOs.macos,
          desktopOs: os,
        ),
      );
      await settle(t);
      return calls;
    }

    Future<void> mouseBack(WidgetTester t) async {
      // Mid-window: the shell or the page over it.
      const at = Offset(640, 400);
      final g = await t.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kBackMouseButton,
      );
      await g.addPointer(location: at);
      await g.down(at);
      await g.up();
      await g.removePointer();
      await settle(t);
    }

    Iterable<String> methods(List<MethodCall> calls) => calls
        .map((c) => c.method)
        .where((m) => m.startsWith('System.exit') || m.startsWith('Utils.'));

    testWidgets('the mouse Back button goes back: the page over the shell, '
        'the section\'s page, then Home; at Home it does nothing', (t) async {
      final os = osOf(defaultTargetPlatform);
      final calls = await pumpDesktop(t, os);
      final shell = t.state<AppShellState>(find.byType(AppShell));

      // A page over the whole shell (as the player): Back closes it first.
      unawaited(
        Navigator.of(shell.context, rootNavigator: true).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('over the shell')),
          ),
        ),
      );
      await settle(t);
      ShellMenuActions(AppMenuModel.instance).openAbout();
      await settle(t);
      await mouseBack(t);
      expect(find.text('over the shell'), findsNothing);
      expect(find.byType(AboutScreen), findsOneWidget);

      await mouseBack(t);
      expect(find.byType(AboutScreen), findsNothing);
      expect(shell.section, Section.settings);

      await mouseBack(t);
      expect(shell.section, Section.home);

      // Home with nothing open: Back never quits a desktop app.
      await mouseBack(t);
      expect(shell.section, Section.home);
      expect(find.byType(AppShell), findsOneWidget);
      expect(methods(calls), isEmpty);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('F11 fills the screen on Windows and Linux; Ctrl+Q quits on '
        'Linux only', (t) async {
      final os = osOf(defaultTargetPlatform);
      final calls = await pumpDesktop(t, os);

      await t.sendKeyEvent(LogicalKeyboardKey.f11);
      await settle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.f11);
      await settle(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(t);

      expect(methods(calls), switch (os) {
        DesktopOs.linux => [
          'Utils.EnterNativeFullscreen',
          'Utils.ExitNativeFullscreen',
          'System.exitApplication',
        ],
        DesktopOs.windows => [
          'Utils.EnterNativeFullscreen',
          'Utils.ExitNativeFullscreen',
        ],
        // macOS: the menu bar's ⌃⌘F and ⌘Q (system items), not these.
        DesktopOs.macos => isEmpty,
      });
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('F11 leaves the full screen that the player entered at once '
        '(BUG-233)', (t) async {
      final calls = await pumpDesktop(t, DesktopOs.windows);
      // The player's F key.
      unawaited(setWindowFullscreen(true));
      await t.sendKeyEvent(LogicalKeyboardKey.f11);
      await settle(t);
      expect(methods(calls).last, 'Utils.ExitNativeFullscreen');
      expect(windowFullscreen.value, isFalse);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('not on TV: no mouse Back of ours (the remote has Back)', (
      t,
    ) async {
      setSurface(t, const Size(1280, 720));
      await t.pumpWidget(
        KinoluneApp(
          services: await demoServices(),
          formFactor: FormFactor.tv,
          menuBar: false,
          shortcuts: true,
          desktopOs: DesktopOs.linux,
        ),
      );
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      shell.select(Section.movies);
      await settle(t);
      await mouseBack(t);
      expect(shell.section, Section.movies);
    });
  });
}
