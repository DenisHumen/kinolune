// SPDX-License-Identifier: MPL-2.0
//
// DSN-034: the update banner in redesign v2. Release notes are rendered
// from Markdown (headings, bullets), without the version title, stray
// punctuation or the sections in other languages; «Что нового» opens and
// closes with an animation (instant under «Reduce motion»); the banner
// floats over the page (the page is not pushed down and nothing opaque
// sits under the glass, so its edges show the page, not black).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/branding.dart';
import 'package:kinolune/features/updates/update_section.dart';
import 'package:kinolune/features/updates/app_version.dart';
import 'package:kinolune/features/updates/installers.dart';
import 'package:kinolune/features/updates/release_notes.dart';
import 'package:kinolune/features/updates/releases.dart';
import 'package:kinolune/features/updates/update_controller.dart';
import 'package:kinolune/features/updates/update_platform.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/theme/kinolune_theme.dart' show KDensity;
import 'package:kinolune/tv_mode/shell/tv_top_bar.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/widgets/expand_reveal.dart';
import 'package:kinolune/widgets/k_overlays.dart';
import 'package:kinolune/widgets/popup_route_watch.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_release_host.dart';
import 'support/release_notes_fixture.dart';
import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

class _Installer extends UpdateInstaller {
  @override
  Future<InstallOutcome> install(File verified) async =>
      InstallOutcome.restartNeeded;
}

String _plain(List<NoteBlock> blocks) => blocks
    .map(
      (b) => switch (b) {
        NoteHeading() => '# ${b.text}',
        NoteBullet() => '* ${b.text}',
        NoteParagraph() => b.text,
      },
    )
    .join('\n');

void main() {
  group('release notes', () {
    final changelog = alpha27Release.changelog;

    test('the changelog stops at «## Скачать · Download»', () {
      expect(changelog, isNot(contains('Скачать')));
      expect(changelog, isNot(contains('|')));
      expect(changelog, isNot(contains('<details>')));
      expect(changelog, contains("What's new (EN)"));
    });

    test('Russian: one language, no title, headings and bullets', () {
      final blocks = releaseNoteBlocks(
        changelog,
        language: 'ru',
        version: '0.1.0-alpha.27',
      );
      final text = _plain(blocks);
      // The banner says the version; the notes do not repeat it.
      expect(text, isNot(contains('0.1.0-alpha.27')));
      expect(text, isNot(contains("What's new")));
      expect(text, isNot(contains('Full v2 redesign')));
      expect(blocks.first, isA<NoteHeading>());
      expect(blocks.first.text, 'Что нового');
      expect(blocks.whereType<NoteHeading>().map((b) => b.text), [
        'Что нового',
        'Исправления',
      ]);
      expect(blocks.whereType<NoteBullet>(), hasLength(10));
      // No Markdown left in the text.
      for (final b in blocks) {
        expect(b.text, isNot(startsWith('- ')), reason: b.text);
      }
    });

    test('English and Ukrainian apps get the English section', () {
      for (final lang in ['en', 'uk']) {
        final blocks = releaseNoteBlocks(
          changelog,
          language: lang,
          version: '0.1.0-alpha.27',
        );
        expect(blocks.first.text, "What's new (EN)", reason: lang);
        expect(_plain(blocks), isNot(contains('Что нового')), reason: lang);
        expect(blocks.whereType<NoteBullet>(), hasLength(1), reason: lang);
      }
    });

    test('stray punctuation lines and empty bullets are dropped', () {
      final blocks = releaseNoteBlocks(
        'Что нового\n- Первое\n-  \n\n. .\n\n---\n**Важно:** второе',
        language: 'ru',
      );
      expect(_plain(blocks), '# Что нового\n* Первое\n**Важно:** второе');
    });

    test('one language only: everything stays', () {
      final blocks = releaseNoteBlocks(
        'Тихие обновления.\n\n- Новая версия качается в фоне',
        language: 'en',
      );
      expect(blocks, hasLength(2));
      expect(blocks.first, isA<NoteParagraph>());
    });

    test('language of a text', () {
      expect(noteLanguage("What's new (EN)"), 'en');
      expect(noteLanguage('Що нового: виправлення і покращення'), 'uk');
      expect(noteLanguage('Что нового: исправления и улучшения'), 'ru');
      expect(noteLanguage('· —'), isNull);
    });

    test('wrapped list items stay one item (alpha.26)', () {
      final blocks = releaseNoteBlocks(
        AppRelease.fromGitHub({
          'tag_name': 'app-v0.1.0-alpha.26',
          'html_url': 'https://example.org/r',
          'body': alpha26Notes,
        })!.changelog,
        language: 'ru',
        version: '0.1.0-alpha.26',
      );
      expect(
        _plain(blocks),
        '# Срочное исправление alpha.25:\n'
        '* Медиатека снова открывается после обновления с alpha.24 (в '
        'alpha.25 изменились комментарии в семи уже применённых миграциях '
        'базы, и ядро отказывалось открывать базу). Вместе с ней '
        'возвращается вход в Twitch. Данные не пострадали.\n'
        '* Базы, созданные на alpha.25, тоже открываются.\n'
        '* Выпущенные миграции теперь защищены тестом от любых изменений.\n'
        'Всё остальное — как в alpha.25.',
      );
      // An indented line after an empty one continues the item too; an
      // unindented one is a paragraph of its own.
      expect(
        _plain(releaseNoteBlocks('- Один\n\n  два\n\nТри.', language: 'ru')),
        '* Один два\nТри.',
      );
    });

    test('notes saved by an older version lose the downloads table', () {
      // Up to alpha.27 the app cut only at «## Downloads».
      for (final lang in ['ru', 'en', 'uk']) {
        final text = _plain(
          releaseNoteBlocks(
            alpha27Notes,
            language: lang,
            version: '0.1.0-alpha.27',
          ),
        );
        expect(text, isNot(contains('|')), reason: lang);
        expect(text, isNot(contains('https://')), reason: lang);
        expect(text, isNot(contains('SHA256SUMS')), reason: lang);
      }
    });

    test('«RU · EN» lines keep the half in the app language (alpha.22)', () {
      final ruBlocks = releaseNoteBlocks(
        alpha22Notes,
        language: 'ru',
        version: '0.1.0-alpha.22',
      );
      expect(ruBlocks.whereType<NoteBullet>(), hasLength(8));
      expect(
        ruBlocks.first.text,
        '**Twitch на Linux под Wayland играет** вместо чёрного экрана '
        '(BUG-028).',
      );
      for (final lang in ['en', 'uk']) {
        final blocks = releaseNoteBlocks(
          alpha22Notes,
          language: lang,
          version: '0.1.0-alpha.22',
        );
        expect(blocks.whereType<NoteBullet>(), hasLength(8), reason: lang);
        expect(
          blocks.first.text,
          '**Twitch plays on Linux under Wayland** instead of a black '
          'player.',
          reason: lang,
        );
        for (final b in blocks) {
          expect(noteLanguage(b.text), 'en', reason: b.text);
        }
      }
    });

    test('«Kinolune X (English):» starts the English part (alpha.23)', () {
      for (final lang in ['en', 'uk']) {
        final blocks = releaseNoteBlocks(
          alpha23Notes,
          language: lang,
          version: '0.1.0-alpha.23',
        );
        final text = _plain(blocks);
        expect(text, isNot(contains('alpha.23')), reason: lang);
        expect(text, isNot(contains('English')), reason: lang);
        expect(text, isNot(contains('Новое')), reason: lang);
        expect(blocks.whereType<NoteBullet>(), hasLength(6), reason: lang);
        expect(blocks.first.text, startsWith('Twitch: our own player'));
      }
      final ruText = _plain(
        releaseNoteBlocks(
          alpha23Notes,
          language: 'ru',
          version: '0.1.0-alpha.23',
        ),
      );
      expect(ruText, startsWith('# Новое:'));
      expect(ruText, contains('# Kinolune OS (дистрибутив):'));
      expect(ruText, isNot(contains('our own player')));
      expect(ruText, isNot(contains('alpha.23')));
      expect(noteLanguage('Kinolune 0.1.0-alpha.23 (English):'), 'en');
      expect(noteLanguage('Kinolune (Українська)'), 'uk');
    });

    test('bold, code and links become spans', () {
      final span = noteSpan('**macOS:** `chmod +x` и [README](x)', null);
      expect(span.toPlainText(), 'macOS: chmod +x и README');
      final bold = span.children!.first as TextSpan;
      expect(bold.style?.fontWeight, FontWeight.w600);
    });
  });

  group('expand animation', () {
    Widget host({required bool open, bool reduce = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ExpandReveal(
                expanded: open,
                child: const SizedBox(key: ValueKey('content'), height: 200),
              ),
            ],
          ),
        ),
      ),
    );

    double heightOf(WidgetTester t) =>
        t.getSize(find.byType(ExpandReveal)).height;

    testWidgets('height and opacity grow, then shrink', (t) async {
      await t.pumpWidget(host(open: false));
      expect(find.byKey(const ValueKey('content')), findsNothing);
      await t.pumpWidget(host(open: true));
      await t.pump(const Duration(milliseconds: 100));
      final mid = heightOf(t);
      expect(mid, greaterThan(0));
      expect(mid, lessThan(200));
      final fade = t.widget<Opacity>(
        find.ancestor(
          of: find.byKey(const ValueKey('content')),
          matching: find.byType(Opacity),
        ),
      );
      expect(fade.opacity, lessThan(1));
      await t.pumpAndSettle();
      expect(heightOf(t), 200);

      await t.pumpWidget(host(open: false));
      await t.pump(const Duration(milliseconds: 60));
      expect(heightOf(t), allOf(greaterThan(0), lessThan(200)));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('content')), findsNothing);
    });

    testWidgets('Reduce motion: instant', (t) async {
      await t.pumpWidget(host(open: false, reduce: true));
      await t.pumpWidget(host(open: true, reduce: true));
      expect(heightOf(t), 200);
      await t.pumpWidget(host(open: false, reduce: true));
      expect(find.byKey(const ValueKey('content')), findsNothing);
    });
  });

  testWidgets('notes view: Markdown, capped height, arrows scroll', (t) async {
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: kLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 360,
              child: ReleaseNotesView(
                notes: alpha27Release.changelog,
                version: '0.1.0-alpha.27',
                maxHeight: 160,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(ReleaseNotesView)).height, 160);
    expect(find.text('Что нового'), findsOneWidget);
    expect(find.textContaining('What'), findsNothing);
    expect(find.text('•'), findsWidgets);
    expect(find.textContaining('- '), findsNothing);
    final scroll = find.descendant(
      of: find.byType(ReleaseNotesView),
      matching: find.byType(Scrollable),
    );
    final position = t.state<ScrollableState>(scroll).position;
    expect(position.maxScrollExtent, greaterThan(0));
    // A remote: focus the notes, «down» scrolls.
    Focus.of(t.element(find.byType(Scrollbar))).requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(position.pixels, greaterThan(0));
  });

  group('banner over the page', () {
    late FakeReleaseHost host;
    late Directory cache;
    late MemoryPreferences prefs;

    setUp(() async {
      PopupRouteWatch.reset();
      host = await FakeReleaseHost.start();
      cache = Directory.systemTemp.createTempSync('dsn034');
      prefs = MemoryPreferences();
    });

    tearDown(() async {
      await host.close();
      cache.deleteSync(recursive: true);
    });

    Future<UpdateController> updated({bool saveNotes = true}) async {
      if (saveNotes) {
        await prefs.write(
          UpdatePrefs.whatsNew,
          jsonEncode({
            'version': '0.1.0-alpha.27',
            'notes': alpha27Release.changelog,
          }),
        );
      }
      final c = UpdateController(
        current: AppVersion.tryParse('0.1.0-alpha.27')!,
        target: const UpdateTarget(
          UpdateKind.windowsInstaller,
          appPath: r'C:\Users\u\AppData\Local\Programs\Kinolune',
        ),
        source: GitHubReleaseSource(api: host.api),
        verify: ({
          required File file,
          required String assetName,
          required List<int> sums,
          required String? signature,
        }) async {},
        cacheDir: Directory('${cache.path}/updates'),
        preferences: prefs,
        installer: _Installer(),
        clock: () => demoNow.toUtc(),
        playback: ValueNotifier(false),
      );
      await c.start();
      return c;
    }

    testWidgets('floats: the page is not pushed, nothing opaque under it', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final c = (await t.runAsync(updated))!;
      final s = await demoServices(updates: c);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(s));
      await settle(t);
      final glass = find.byKey(const ValueKey('update-banner-glass'));
      expect(glass, findsOneWidget);
      expect(
        find.text(ru.updatesUpdatedTo(kAppName, '0.1.0-alpha.27')),
        findsOneWidget,
      );
      // The page starts at the top of the window, under the banner.
      expect(t.getTopLeft(find.byType(AppShell)).dy, 0);
      final g = t.getRect(glass);
      expect(t.getRect(find.byType(AppShell)).contains(g.center), isTrue);
      // DSN-047, DSN-054: a card in the corner under the bar.
      final bar = t.getRect(find.byKey(const ValueKey('nav-desktop-bar')));
      expect(g.width, lessThanOrEqualTo(kUpdateCardWidth));
      expect(g.top, greaterThan(bar.bottom));
      expect(g.right, closeTo(bar.right, 1));
      // No opaque fill between the glass and the page: what shows at its
      // rounded corners and through it is the page.
      final stack = find
          .ancestor(of: glass, matching: find.byType(Stack))
          .first;
      Finder between(Type type) => find.ancestor(
        of: glass,
        matching: find.descendant(of: stack, matching: find.byType(type)),
      );
      expect(between(ColoredBox), findsNothing);
      expect(between(DecoratedBox), findsNothing);
      for (final m in t.widgetList<Material>(between(Material))) {
        expect(m.type, MaterialType.transparency);
      }

      // «Что нового» opens smoothly, and closes again.
      await t.tap(find.byKey(const ValueKey('update-whats-new-notes')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      final notes = find.byKey(const ValueKey('update-whats-new-changelog'));
      expect(notes, findsOneWidget);
      final mid = t.getSize(glass).height;
      await settle(t, 6);
      final open = t.getSize(glass).height;
      expect(open, greaterThan(mid));
      expect(find.text('Что нового'), findsOneWidget);
      expect(find.textContaining('Full v2 redesign'), findsNothing);
      // The notes scroll inside a capped box.
      expect(t.getSize(notes).height, lessThanOrEqualTo(320));
      // The page did not move.
      expect(t.getTopLeft(find.byType(AppShell)).dy, 0);

      await t.tap(find.byKey(const ValueKey('update-whats-new-notes')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(t.getSize(glass).height, lessThan(open));
      await settle(t, 6);
      expect(notes, findsNothing);
      await t.tap(find.byKey(const ValueKey('update-whats-new-close')));
      await settle(t, 4);
      expect(find.byKey(const ValueKey('update-whats-new')), findsNothing);
    });

    testWidgets('notes saved by an older version show without the table', (
      t,
    ) async {
      final c = (await t.runAsync(() async {
        await prefs.write(
          UpdatePrefs.whatsNew,
          jsonEncode({'version': '0.1.0-alpha.27', 'notes': alpha27Notes}),
        );
        return updated(saveNotes: false);
      }))!;
      final notes = c.whatsNew!.notes;
      expect(notes, isNot(contains('|')));
      expect(notes, isNot(contains('Скачать')));
      expect(notes, contains('Что нового'));
    });

    for (final width in [1280.0, 1024.0]) {
      testWidgets('desktop $width: clear of the menu', (t) async {
        setSurface(t, Size(width, 800));
        final c = (await t.runAsync(updated))!;
        final s = await demoServices(updates: c);
        s.navSidebar.value = true;
        await t.pumpWidget(testApp(s));
        await settle(t);
        await t.tap(find.byKey(const ValueKey('update-whats-new-notes')));
        await settle(t, 6);
        final left = AppShell.chromeLeft.value;
        final g = t.getRect(find.byKey(const ValueKey('update-banner-glass')));
        expect(g.left, greaterThanOrEqualTo(left + 8));
        expect(g.right, lessThanOrEqualTo(width - 8));
      });
    }

    testWidgets('a dialog or a sheet hides the banner', (t) async {
      setSurface(t, const Size(1280, 800));
      final c = (await t.runAsync(updated))!;
      final s = await demoServices(updates: c);
      await t.pumpWidget(testApp(s));
      await settle(t);
      final fade = find.byKey(const ValueKey('update-banner-popup-fade'));
      double opacity() => t.widget<AnimatedOpacity>(fade).opacity;
      bool ignored() => t
          .widget<IgnorePointer>(
            find.ancestor(of: fade, matching: find.byType(IgnorePointer)).first,
          )
          .ignoring;
      expect(opacity(), 1);
      expect(ignored(), isFalse);

      // A dialog on the root navigator.
      unawaited(
        showKDialog<void>(
          context: t.element(find.byType(AppShell)),
          builder: (_) => const AlertDialog(content: Text('dialog')),
        ),
      );
      await settle(t, 4);
      expect(opacity(), 0);
      expect(ignored(), isTrue);
      Navigator.of(t.element(find.text('dialog'))).pop();
      await settle(t, 4);
      expect(opacity(), 1);
      expect(ignored(), isFalse);

      // A sheet on a section's navigator.
      unawaited(
        showKSheet<void>(
          context: t.element(find.byType(HomeScreen)),
          builder: (_) => const Text('sheet'),
        ),
      );
      await settle(t, 4);
      expect(find.text('sheet'), findsOneWidget);
      expect(opacity(), 0);
      Navigator.of(t.element(find.text('sheet'))).pop();
      await settle(t, 4);
      expect(opacity(), 1);
    });

    testWidgets('TV: in the corner of all notices, reached with the remote, '
        'the changelog in a window (DSN-054)', (t) async {
      setSurface(t, const Size(960, 540));
      final c = (await t.runAsync(updated))!;
      final s = await demoServices(updates: c);
      await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
      await settle(t);
      final glass = find.byKey(const ValueKey('update-banner-glass'));
      // The page has the whole screen.
      expect(
        t.getRect(find.byType(AppShell)),
        const Rect.fromLTWH(0, 0, 960, 540),
      );
      final g = t.getRect(glass);
      expect(g.top, greaterThan(TvTopBar.bottom));
      // The margin of the page, where the bar ends too.
      final margin = KDensity.of(t.element(glass)).pageInsets.right;
      expect(g.right, closeTo(960 - margin, 2));
      // One row, or two with the wide letters of the tests.
      expect(g.height, lessThan(130));

      // Up past the menu is the capsule.
      final notes = find.byKey(const ValueKey('update-whats-new-notes'));
      bool on(Finder f) =>
          f.evaluate().isNotEmpty &&
          Focus.of(
            t.element(find.descendant(of: f, matching: find.byType(Text))),
          ).hasPrimaryFocus;
      for (var i = 0; i < 8 && !on(notes); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await settle(t, 2);
      }
      expect(on(notes), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(t, 8);
      expect(find.byType(FormWindow), findsOneWidget);
      expect(
        find.byKey(const ValueKey('update-whats-new-changelog')),
        findsOneWidget,
      );
      Navigator.of(t.element(find.byType(FormWindow))).pop();
      await settle(t, 8);
      expect(find.byType(FormWindow), findsNothing);
      expect(glass, findsOneWidget);
    });

    testWidgets('TV: never over the element in focus (DSN-054)', (t) async {
      setSurface(t, const Size(960, 540));
      final c = (await t.runAsync(updated))!;
      final s = await demoServices(updates: c);
      await t.pumpWidget(
        testApp(s, formFactor: FormFactor.tv, section: Section.movies),
      );
      await settle(t);
      final glass = find.byKey(const ValueKey('update-banner-glass'));
      // Along the first row to its end, under the corner.
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
      for (var i = 0; i < 12; i++) {
        final node = FocusManager.instance.primaryFocus!;
        if (node is! FocusScopeNode) {
          expect(
            t.getRect(glass).overlaps(node.rect),
            isFalse,
            reason: 'step $i: ${node.rect}',
          );
        }
        await t.sendKeyEvent(
          i.isOdd
              ? LogicalKeyboardKey.arrowDown
              : LogicalKeyboardKey.arrowRight,
        );
        await settle(t, 6);
      }
    });
  }, skip: !AppFlavor.selfUpdate);
}
