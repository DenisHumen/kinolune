// SPDX-License-Identifier: MPL-2.0
//
// Keyboard focus order of the key screens (UI-021): Tab walks every screen
// without a trap, in reading order (navigation first, then the page from top
// to bottom), Shift+Tab walks back the same way, and every element that
// takes focus has a name for screen readers. On TV the D-pad leaves the
// navigation for the page and comes back.

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_actions.dart' show detailMoreKey;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

typedef _Step = Future<void> Function(WidgetTester t, AppLocalizations l);

Future<void> _tap(WidgetTester t, Finder f) async {
  await showClearOfBar(t, f.first);
  await settle(t, 4);
  await t.tap(f.first);
  await settle(t, 10);
}

/// One focus stop: where it is and what a screen reader calls it.
class _Stop {
  _Stop(this.node, this.rect, this.name);
  final FocusNode node;
  final Rect rect;
  final String name;

  @override
  String toString() => '"$name" at ${rect.topLeft}';
}

_Stop? _current(WidgetTester t) {
  final node = FocusManager.instance.primaryFocus;
  final ctx = node?.context;
  if (node == null || ctx == null || !ctx.mounted) return null;
  final box = ctx.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  final rect = box.localToGlobal(Offset.zero) & box.size;
  return _Stop(node, rect, _name());
}

/// The label, tooltip, value or hint of the semantics node that has input
/// focus: what TalkBack, VoiceOver, Narrator and Orca announce for it.
String _name() {
  final focused = find.semantics.byFlag(SemanticsFlag.isFocused).evaluate();
  for (final node in focused) {
    final data = node.getSemanticsData();
    final name = [
      data.label,
      data.tooltip,
      data.value,
      data.hint,
    ].where((s) => s.trim().isNotEmpty).join(' / ');
    if (name.isNotEmpty) return name;
  }
  return '';
}

Future<void> _tab(WidgetTester t, {bool back = false}) async {
  if (back) {
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  } else {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
  }
  await settle(t, 2);
}

/// Whether [s] is the stop [first]: the same node or, when that one was
/// rebuilt (a lazily built list dropped and built it again), the control in
/// the same place (its label may differ: Home's banner changes its title).
bool _same(_Stop s, _Stop first) {
  if (identical(s.node, first.node)) return true;
  if (first.node.context?.mounted ?? false) return false;
  return (s.rect.topLeft - first.rect.topLeft).distance < 2;
}

/// Presses Tab until focus has gone round once: back where it started,
/// through the page and, with [inNav] (the app's sidebar), the sidebar.
/// Long lazily built pages and rows count no differently (UI-060): their
/// first stops come back. The first stop is the focus before the first key
/// press, when there is one.
///
/// Fails on a keyboard trap: focus not moving, or no round in [max] steps.
Future<List<_Stop>> _cycle(
  WidgetTester t, {
  bool Function(_Stop s)? inNav,
  int max = 1500,
}) async {
  // A route's own scope (focus after opening a page) is no Tab stop.
  var initial = _current(t);
  if (initial?.node is FocusScopeNode) initial = null;
  final stops = <_Stop>[?initial];
  for (var i = 0; i < max; i++) {
    await _tab(t);
    final s = _current(t);
    expect(s, isNotNull, reason: 'Tab #$i left the focus nowhere');
    expect(
      s!.node,
      isNot(isA<FocusScopeNode>()),
      reason: 'Tab #$i left the focus on a scope after ${stops.lastOrNull}',
    );
    if (stops.isNotEmpty && identical(s.node, stops.last.node)) {
      fail(
        'Tab #$i did not move the focus from ${stops.last}; before: '
        '${stops.reversed.skip(1).take(4).join(', ')}',
      );
    }
    if (stops.isNotEmpty && _same(s, stops.first)) return stops;
    stops.add(s);
  }
  fail('no Tab round in $max steps: ${stops.take(12).join(', ')} …');
}

final _screens = <String, (Section, _Step?)>{
  'home': (Section.home, null),
  'movies': (Section.movies, null),
  'movie-detail': (
    Section.movies,
    (t, _) => _tap(t, find.text('The Quiet Orbit')),
  ),
  'show-detail': (
    Section.shows,
    (t, _) => _tap(t, find.text('Moonlit Bureau')),
  ),
  'music': (Section.music, null),
  'album': (Section.music, (t, _) => _tap(t, find.text('Nocturne Avenue'))),
  'search': (Section.search, null),
  'settings': (Section.settings, null),
  'sources': (Section.settings, (t, l) => _tap(t, find.text(l.sourcesManage))),
  'twitch': (Section.twitch, null),
};

Future<AppServices> _services(Section section) async {
  final s = section == Section.twitch
      ? await twitchServices()
      : await demoServices();
  await s.setLocale(const Locale('en'));
  return s;
}

void main() {
  setUpAll(loadAppFonts);
  final l = lookupAppLocalizations(const Locale('en'));

  group('Tab order on desktop', () {
    for (final MapEntry(key: name, value: (section, step))
        in _screens.entries) {
      testWidgets(name, (t) async {
        final semantics = t.ensureSemantics();
        setSurface(t, const Size(1280, 800));
        final services = await _services(section);
        await t.pumpWidget(testApp(services, section: section));
        await settle(t, 10);
        await step?.call(t, l);
        await settle(t, 6);

        // DSN-053: the navigation is the bar over the top of the page.
        final bar = find.byKey(const ValueKey('nav-desktop-bar'));
        expect(bar, findsOneWidget);
        final navBox = t.getRect(bar);
        bool inNav(_Stop s) =>
            (s.rect.center.dy - navBox.center.dy).abs() < 4 &&
            s.rect.height <= navBox.height + 1;

        final forward = await _cycle(t, inNav: inNav);
        expect(forward.length, greaterThan(3), reason: '$forward');

        // Every stop is in the window when it gets focus (WCAG 2.4.11) and
        // has a name for screen readers.
        final screen = Offset.zero & const Size(1280, 800);
        final hidden = forward.where((s) => !screen.overlaps(s.rect)).toList();
        expect(hidden, isEmpty, reason: 'focus outside the window');
        final unnamed = forward.where((s) => s.name.isEmpty).toList();
        expect(unnamed, isEmpty, reason: 'focusable without a label');

        // Reading order: the page, then the sidebar as one block from top
        // to bottom, then the page again from its top to the start.
        final firstNav = forward.indexWhere(inNav);
        expect(firstNav, greaterThan(0), reason: 'no sidebar: $forward');
        final nav = forward.skip(firstNav).takeWhile(inNav).toList();
        expect(
          forward.skip(firstNav + nav.length).any(inNav),
          isFalse,
          reason: 'interleaved: $forward',
        );
        final navLefts = nav.map((s) => s.rect.left).toList();
        expect(
          navLefts,
          orderedEquals([...navLefts]..sort()),
          reason: 'sidebar items out of order: $nav',
        );

        // Shift+Tab undoes Tab, stop by stop, where Tab moved forward in
        // reading order (lazily built rows included, UI-060).
        var checked = 0;
        for (var i = 0; i < 30 && checked < 10; i++) {
          final a = _current(t)!;
          await _tab(t);
          final b = _current(t)!;
          final forwardMove =
              b.rect.top > a.rect.bottom - 1 ||
              (b.rect.top - a.rect.top).abs() < 2 && b.rect.left > a.rect.left;
          if (!forwardMove ||
              a.node is FocusScopeNode ||
              inNav(a) ||
              inNav(b)) {
            continue;
          }
          await _tab(t, back: true);
          final back = _current(t)!;
          // (A rebuilt row gives the same control a new node: by name then.)
          final gone = !(a.node.context?.mounted ?? false);
          expect(
            gone ? back.name : back.node,
            gone ? a.name : same(a.node),
            reason: 'Shift+Tab from $b does not return to $a',
          );
          await _tab(t);
          checked++;
        }
        final pageStops = forward.where((s) => !inNav(s)).length;
        expect(
          checked > 0 || pageStops < 4,
          isTrue,
          reason: 'no Tab move checked',
        );

        services.music.pause();
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
        semantics.dispose();
      });
    }

    testWidgets('detail page: Back, then the actions in rows', (t) async {
      final semantics = t.ensureSemantics();
      setSurface(t, const Size(1280, 800));
      final services = await _services(Section.movies);
      await t.pumpWidget(testApp(services, section: Section.movies));
      await settle(t, 10);
      await _tap(t, find.text('The Quiet Orbit'));
      // Focus starts on the primary action (TV and keyboard users press
      // Enter to play).
      final start = _current(t);
      expect(start?.name, contains('Resume'));
      final stops = await _cycle(t, inNav: (s) => s.rect.bottom <= 62);
      final names = stops.map((s) => s.name).toList();
      final resume = names.indexWhere((n) => n.contains('Resume'));
      // DSN-038: one row — Resume, the round buttons, «•••» last; «С
      // начала» and «Исправить распознавание» are entries of «•••».
      final more = names.indexWhere((n) => n.contains(l.detailMenuMore));
      expect(resume, greaterThanOrEqualTo(0), reason: '$names');
      expect(more, greaterThan(resume), reason: '$names');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      semantics.dispose();
    });

    // UI-060: a row of episodes scrolled to its last card is entered at
    // the first one again, and Shift+Tab from the next row comes back to
    // the last one.
    testWidgets('a scrolled lazy row is entered at its start', (t) async {
      final semantics = t.ensureSemantics();
      setSurface(t, const Size(1280, 800));
      final services = await _services(Section.shows);
      await t.pumpWidget(testApp(services, section: Section.shows));
      await settle(t, 10);
      await _tap(t, find.text('Moonlit Bureau'));
      String label() => _current(t)?.node.debugLabel ?? '';
      Future<void> tabTo(bool Function() done, {bool back = false}) async {
        for (var i = 0; i < 60 && !done(); i++) {
          await _tab(t, back: back);
        }
        expect(done(), isTrue, reason: 'focus at ${_current(t)}');
      }

      await tabTo(() => label() == 'episode-7');
      final row = Scrollable.of(
        _current(t)!.node.context!,
        axis: Axis.horizontal,
      );
      expect(row.position.pixels, greaterThan(0), reason: 'row not scrolled');
      await _tab(t);
      expect(label(), isNot(startsWith('episode-')));
      // Shift+Tab: back into the row at its last card.
      await _tab(t, back: true);
      expect(label(), 'episode-7');
      await _tab(t);
      // Round the sidebar and the page top: in at the first episode.
      await tabTo(() => label().startsWith('episode-'));
      expect(label(), 'episode-0');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      semantics.dispose();
    });

    testWidgets('player controls are reachable with Tab', (t) async {
      final semantics = t.ensureSemantics();
      setSurface(t, const Size(1280, 800));
      final services = await _services(Section.movies);
      await t.pumpWidget(testApp(services, section: Section.movies));
      await settle(t, 10);
      await _tap(t, find.text('The Quiet Orbit'));
      await _tap(t, find.byIcon(Icons.play_arrow_rounded));
      final stops = await _cycle(t);
      final names = stops.map((s) => s.name).join(' | ');
      expect(stops.where((s) => s.name.isEmpty), isEmpty, reason: names);
      for (final control in ['Pause', 'Back']) {
        expect(names, contains(control), reason: names);
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      semantics.dispose();
    });
  });

  // QA-009: the dialogs and sub-pages the UI-021 list left to manual checks.
  // Tab goes round without a trap, every stop is on screen and named.
  group('Tab order in dialogs and sub-pages', () {
    Future<void> openSetting(WidgetTester t, String text) async {
      await showClear(t, find.text(text).last);
      await settle(t, 4);
      await t.tap(find.text(text).last);
      await settle(t, 10);
    }

    final pages = <String, (Section, _Step)>{
      'add source': (
        Section.settings,
        (t, l) => openSetting(t, l.addSourceTitle),
      ),
      'SMB form': (
        Section.settings,
        (t, l) async {
          await openSetting(t, l.addSourceTitle);
          await pickSourceKind(t, SourceType.smb);
        },
      ),
      'devices': (
        Section.settings,
        (t, l) async {
          await openSettingsGroup(t, 'devices');
          await openSetting(t, l.devicesTitle);
        },
      ),
      'about': (
        Section.settings,
        (t, l) async {
          await openSettingsGroup(t, 'about');
          await openSetting(t, l.settingsAboutApp('Kinolune'));
        },
      ),
      'subtitle style': (
        Section.settings,
        (t, l) async {
          await openSettingsGroup(t, 'playback');
          await openSetting(t, l.subtitlesStyleTitle);
        },
      ),
      'fix match': (
        Section.movies,
        (t, l) async {
          await _tap(t, find.text('The Quiet Orbit'));
          await _tap(t, find.byKey(detailMoreKey));
          await _tap(t, find.text(l.commonFixMatch));
        },
      ),
      'twitch channel': (
        Section.twitch,
        (t, _) =>
            _tap(t, find.byKey(const ValueKey('twitch-favorite-pixelheron'))),
      ),
    };

    for (final MapEntry(key: name, value: (section, step)) in pages.entries) {
      testWidgets(name, (t) async {
        final semantics = t.ensureSemantics();
        setSurface(t, const Size(1280, 800));
        final services = await _services(section);
        await t.pumpWidget(testApp(services, section: section));
        await settle(t, 10);
        await step(t, l);
        await settle(t, 6);
        // A round ends back at the start, also on long lazily built pages
        // whose top (Back) is dropped once scrolled away (UI-060).
        final stops = await _cycle(t, inNav: (s) => s.rect.bottom <= 62);
        expect(stops.length, greaterThan(1), reason: '$stops');
        final screen = Offset.zero & const Size(1280, 800);
        expect(
          stops.where((s) => !screen.overlaps(s.rect)),
          isEmpty,
          reason: 'focus outside the window: $stops',
        );
        expect(
          stops.where((s) => s.name.isEmpty),
          isEmpty,
          reason: 'focusable without a label: $stops',
        );
        services.music.pause();
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
        semantics.dispose();
      });
    }
  });

  testWidgets('TV: the D-pad enters the page, Back returns to the menu', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    setSurface(t, const Size(960, 540), dpr: 2);
    final services = await _services(Section.home);
    await t.pumpWidget(testApp(services, formFactor: FormFactor.tv));
    await settle(t, 10);
    final start = _current(t);
    expect(start, isNotNull, reason: 'nothing is focused on TV start');
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    final down = _current(t)!;
    expect(down.node, isNot(same(start!.node)));
    expect(down.node.debugLabel ?? '', isNot(startsWith('menu-')));
    expect(down.name, isNotEmpty, reason: 'focused card without a label');
    // DSN-065: the first stop in Home is the first card.
    expect(down.node.debugLabel, startsWith('tv-first-'));
    // Back returns to the menu (01 §4.2).
    await pressKey(t, LogicalKeyboardKey.escape);
    expect(_current(t)!.node.debugLabel, 'menu-home');
    // Up from the page's first row does too (UI-060, the tvOS tab bar);
    // lower rows go up a row first.
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    // The page turns to every shelf (DSN-065): where a row is on the page,
    // not on the screen.
    double place() =>
        _current(t)!.node.rect.top +
        t.state<ScrollableState>(pageScrollables().first).position.pixels;
    final first = place();
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await settle(t, 6);
    final second = place();
    expect(second, greaterThan(first));
    await pressKey(t, LogicalKeyboardKey.arrowUp);
    final up = _current(t)!;
    expect(up.node.debugLabel ?? '', isNot(startsWith('menu-')));
    await settle(t, 6);
    expect(place(), lessThan(second));
    // The capsule «Details» stands between the first row and the menu.
    await pressKey(t, LogicalKeyboardKey.arrowUp, times: 2);
    expect(_current(t)!.node.debugLabel, 'menu-home');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    semantics.dispose();
  });
}
