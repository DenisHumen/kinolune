// SPDX-License-Identifier: MPL-2.0
//
// UI-026: in-app notice banners — the queue, the card over the app (focus
// with a remote, Back, auto-hide, Reduce Motion, screen readers) and the
// events that feed it. With KINOLUNE_SCREENSHOTS_DIR set the phone, desktop
// and Android TV frames go to docs/screenshots/progress/ui-026:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/ui-026 \
//     flutter test test/in_app_notices_test.dart

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/tv_mode/quick_menu/quick_menu.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));
final en = lookupAppLocalizations(const Locale('en'));

InAppNotice _n(
  String id, {
  InAppNoticeKind kind = InAppNoticeKind.library,
  String? body,
  NoticeAction? onAction,
  VoidCallback? onDismiss,
  Duration duration = InAppNotice.defaultDuration,
}) => InAppNotice(
  id: id,
  kind: kind,
  title: (_) => id,
  body: body == null ? null : (_) => body,
  onAction: onAction,
  onDismiss: onDismiss,
  duration: duration,
);

final _card = find.byKey(const ValueKey('in-app-notice'));
final _message = find.byKey(const ValueKey('tv-message'));
final _action = find.byKey(const ValueKey('notice-action'));
final _dismiss = find.byKey(const ValueKey('notice-dismiss'));

String? get _focusLabel => FocusManager.instance.primaryFocus?.debugLabel;

bool get _onCard =>
    _focusLabel == 'notice action' || _focusLabel == 'notice dismiss';

Future<AppServices> _app(
  WidgetTester t, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
  double dpr = 1,
  Locale locale = const Locale('en'),
  FakeDeviceSync? sync,
}) async {
  setSurface(t, size, dpr: dpr);
  final s = await demoServices(sync: sync);
  s.locale.value = locale;
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t);
  return s;
}

void main() {
  setUpAll(loadAppFonts);

  group('queue', () {
    test('one at a time, in order; the same id replaces its text', () {
      final q = InAppNotices();
      expect(q.post(_n('a')), isTrue);
      q.post(_n('b'));
      q.post(_n('c', body: 'one'));
      q.post(_n('c', body: 'two'));
      expect(q.current!.id, 'a');
      expect(q.queued.map((n) => n.id), ['b', 'c']);
      expect(q.queued.last.body!(en), 'two');
      final serial = q.serial;
      q.post(_n('a', body: 'new text'));
      expect(q.serial, serial, reason: 'same notice, new text');
      expect(q.current!.body!(en), 'new text');
      q.expire();
      expect(q.current!.id, 'b');
      q.expire();
      q.expire();
      expect(q.current, isNull);
      expect(q.contains('a'), isFalse);
    });

    test('a long queue drops the oldest waiting notice', () {
      final q = InAppNotices(maxQueued: 2);
      for (final id in ['a', 'b', 'c', 'd']) {
        q.post(_n(id));
      }
      expect(q.current!.id, 'a');
      expect(q.queued.map((n) => n.id), ['c', 'd']);
    });

    test('dismiss runs onDismiss, expiry does not; remove and clear', () {
      var dismissed = 0;
      final q = InAppNotices()
        ..post(_n('a', onDismiss: () => dismissed++))
        ..post(_n('b', onDismiss: () => dismissed++))
        ..post(_n('c'));
      q.expire();
      expect(dismissed, 0);
      q.dismiss();
      expect(dismissed, 1);
      expect(q.current!.id, 'c');
      q.post(_n('d'));
      q.remove('d');
      expect(q.queued, isEmpty);
      q.clear();
      expect(q.current, isNull);
    });

    test('the filter hook refuses notices (UI-025 protected libraries)', () {
      final q = InAppNotices()..filter = (n) => n.itemId != 'secret';
      expect(
        q.post(
          const InAppNotice(
            id: 'x',
            kind: InAppNoticeKind.library,
            title: _title,
            itemId: 'secret',
          ),
        ),
        isFalse,
      );
      expect(q.current, isNull);
      expect(q.post(_n('ok')), isTrue);
    });
  });

  group('card', () {
    testWidgets('a downloaded season is one card (BUG-192)', (t) async {
      final backend = FakeOfflineBackend(titles: const {});
      setSurface(t, const Size(1280, 800));
      final s = await demoServices(offline: OfflineController(backend));
      s.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(s));
      await settle(t);
      for (final (i, title) in ['Dark · S1 · E1', 'E2', 'E3'].indexed) {
        backend.addCopy('e$i', title, 1000);
        await s.offline!.refresh();
      }
      await settle(t);
      expect(s.notices.current!.title(ru), 'Готовы 3 загрузки');
      expect(s.notices.queued, isEmpty);
      expect(s.notices.current!.actionLabel!(ru), ru.offlineScreenTitle);

      // The next one, later, is a card of its own.
      s.notices.clear();
      backend.addCopy('e9', 'Dark · S1 · E9', 1000);
      await s.offline!.refresh();
      await settle(t);
      expect(s.notices.current!.title(ru), 'Dark · S1 · E9');
      expect(s.notices.current!.actionLabel!(ru), ru.noticePlay);
      s.notices.clear();
      await settle(t);
    });

    testWidgets('waits while a dialog is open (BUG-177)', (t) async {
      final s = await _app(t);
      s.notices.post(_n('a new film'));
      await settle(t);
      expect(_card, findsOneWidget);

      final context = t.element(find.byType(Scaffold).first);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('A dialog')),
        ),
      );
      await settle(t, 8);
      expect(_card, findsNothing);
      // Its time does not run while nobody sees it.
      await t.pump(InAppNotice.defaultDuration * 2);

      // The field a phone types into is often in a dialog.
      s.notices.post(_n('phone', kind: InAppNoticeKind.remoteInput));
      await settle(t, 8);
      expect(_card, findsOneWidget);
      s.notices.remove('phone');
      await settle(t, 8);
      expect(_card, findsNothing);

      Navigator.of(t.element(find.text('A dialog'))).pop();
      await settle(t, 8);
      expect(find.text('a new film'), findsOneWidget);
      s.notices.clear();
      await settle(t);
    });

    testWidgets('shows over the app without taking focus and hides by itself', (
      t,
    ) async {
      final s = await _app(t, ff: FormFactor.tv, size: const Size(1920, 1080));
      final before = FocusManager.instance.primaryFocus;
      expect(before, isNotNull);
      s.notices
        ..post(_n('First', body: 'body one'))
        ..post(_n('Second'));
      await settle(t, 4);
      expect(_message, findsOneWidget);
      expect(find.text('First'), findsOneWidget);
      expect(find.text('Second'), findsNothing);
      // Read and gone (DSN-074): nothing to press, nowhere for the remote.
      expect(_action, findsNothing);
      expect(_dismiss, findsNothing);
      await pressKey(t, LogicalKeyboardKey.f6);
      expect(FocusManager.instance.primaryFocus, same(before));
      // Top right on TV, whose canvas is half of this screen (DSN-061).
      final box = t.getRect(_message);
      expect(box.right, greaterThan(1920 - 120));
      expect(box.top, closeTo(156, 2));
      expect(box.width, closeTo(520, 2));

      await t.pump(InAppNotice.defaultDuration);
      await settle(t, 4);
      expect(find.text('First'), findsNothing);
      expect(find.text('Second'), findsOneWidget);
      await t.pump(InAppNotice.defaultDuration);
      await settle(t, 4);
      expect(_message, findsNothing);
      expect(FocusManager.instance.primaryFocus, same(before));
    });

    testWidgets('a TV keeps what came in «Уведомления» of the quick menu', (
      t,
    ) async {
      final s = await _app(t, ff: FormFactor.tv, size: const Size(960, 540));
      final opened = <String>[];
      s.notices
        ..post(_n('First', body: 'one', onAction: (_) => opened.add('First')))
        ..post(_n('Second', onAction: (_) => opened.add('Second')))
        ..post(_n('Typing', kind: InAppNoticeKind.remoteInput));
      expect(s.notices.kept.map((n) => n.id), ['Second', 'First']);
      s.notices
        ..expire()
        ..expire()
        ..remove('Typing');
      await settle(t, 4);
      expect(
        toggleTvQuickMenu(TvRoot.maybeOf(t.element(find.byType(AppShell)))),
        isTrue,
      );
      await settle(t, 6);
      final tile = find.byKey(const ValueKey('tv-quick-notices'));
      expect(find.descendant(of: tile, matching: find.text('2')), findsOne);
      await t.tap(tile);
      await settle(t, 6);
      await capture(t, 'dsn-074-notices');
      expect(find.text('First'), findsOneWidget);
      // The newest has the remote.
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await pressKey(t, LogicalKeyboardKey.enter);
      await settle(t, 8);
      expect(opened, ['First']);
      expect(s.notices.kept.map((n) => n.id), ['Second']);
      expect(find.byKey(const ValueKey('tv-quick-menu')), findsNothing);
      // Another person sees nothing of it.
      s.notices.clear();
      expect(s.notices.kept, isEmpty);
    });

    testWidgets('remote: Up at the top reaches the card, Down returns, '
        'Back closes', (t) async {
      final s = await _app(t, ff: FormFactor.tv, size: const Size(1920, 1080));
      var dismissed = 0;
      s.notices.post(
        _n(
          'Severance',
          // The one card with buttons on a TV (DSN-074).
          kind: InAppNoticeKind.remoteInput,
          body: 'New episode',
          onAction: (_) {},
          onDismiss: () => dismissed++,
        ),
      );
      await settle(t, 4);
      // Up until the page has nothing above: then the card.
      for (var i = 0; i < 12 && !_onCard; i++) {
        final was = FocusManager.instance.primaryFocus;
        await pressKey(t, LogicalKeyboardKey.arrowUp);
        if (_onCard) {
          expect(_focusLabel, 'notice action');
          // Down: back where the focus was before.
          await pressKey(t, LogicalKeyboardKey.arrowDown);
          expect(FocusManager.instance.primaryFocus, same(was));
          await pressKey(t, LogicalKeyboardKey.arrowUp);
          break;
        }
      }
      expect(_onCard, isTrue);
      // Left and right move between the buttons.
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(_focusLabel, 'notice dismiss');
      await pressKey(t, LogicalKeyboardKey.arrowLeft);
      expect(_focusLabel, 'notice action');
      // The card stays while it has the focus.
      await t.pump(InAppNotice.defaultDuration * 3);
      await settle(t, 2);
      expect(_card, findsOneWidget);
      await capture(t, '03-tv-focused');

      // Back closes it; the focus is back on the page.
      // The remote's Back (KEYCODE_BACK).
      await t.sendKeyEvent(
        LogicalKeyboardKey.goBack,
        platform: 'web',
        physicalKey: PhysicalKeyboardKey.browserBack,
      );
      await settle(t, 4);
      expect(_card, findsNothing);
      expect(dismissed, 1);
      expect(_onCard, isFalse);
      expect(FocusManager.instance.primaryFocus, isNotNull);
    });

    testWidgets(
      'a remote on the page goes up the page first, not to the card',
      (t) async {
        final s = await _app(t, ff: FormFactor.tv, size: const Size(960, 540));
        s.notices.post(
          _n(
            'a',
            kind: InAppNoticeKind.remoteInput,
            body: 'b',
            onAction: (_) {},
          ),
        );
        await settle(t, 4);
        for (var i = 0; i < 3; i++) {
          await pressKey(t, LogicalKeyboardKey.arrowDown);
        }
        final low = FocusManager.instance.primaryFocus;
        await pressKey(t, LogicalKeyboardKey.arrowUp);
        expect(_onCard, isFalse);
        expect(FocusManager.instance.primaryFocus, isNot(same(low)));
      },
    );

    for (final (name, ff, size) in const [
      ('a tablet', FormFactor.phone, Size(834, 1112)),
      ('a tablet on its side', FormFactor.phone, Size(1112, 834)),
      ('a computer', FormFactor.desktop, Size(1280, 800)),
      ('a TV', FormFactor.tv, Size(960, 540)),
    ]) {
      testWidgets('leaves the menu of $name free and has a cross (DSN-054)', (
        t,
      ) async {
        final s = await _app(t, ff: ff, size: size);
        s.notices.post(
          _n(
            'A stream with quite a long name is on air now',
            kind: ff == FormFactor.tv
                ? InAppNoticeKind.remoteInput
                : InAppNoticeKind.live,
            body: 'And a second line that says what goes on there',
            onAction: (_) {},
          ),
        );
        await settle(t, 6);
        final card = t.getRect(
          find.byKey(const ValueKey('in-app-notice-glass')),
        );
        final bar = t.getRect(find.byKey(const ValueKey('nav-top-glass')));
        expect(card.overlaps(bar), isFalse, reason: '$card on $bar');
        expect(card.top, greaterThan(bar.bottom));
        expect(card.right, closeTo(size.width, 48));
        expect(_dismiss, findsOneWidget);
        await t.tap(_dismiss);
        await settle(t, 6);
        expect(_card, findsNothing);
      });
    }

    testWidgets('words that do not fit beside the button push it under them', (
      t,
    ) async {
      Future<(Rect, Rect)> at(FormFactor ff, Size size) async {
        final s = await _app(t, ff: ff, size: size);
        s.notices.post(
          _n(
            'Cosmos Laundromat',
            body: 'The large television in the living room · 41:11',
            onAction: (_) {},
          ),
        );
        await settle(t, 6);
        // All of it can be read.
        final words = t.renderObject<RenderParagraph>(
          find.text('The large television in the living room · 41:11'),
        );
        expect(words.didExceedMaxLines, isFalse);
        final rects = (
          t.getRect(find.text('Cosmos Laundromat').last),
          t.getRect(_action),
        );
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
        return rects;
      }

      final (title, button) = await at(FormFactor.phone, const Size(390, 844));
      expect(button.top, greaterThan(title.bottom));
      expect(button.left, closeTo(title.left, 4));
      final (wide, beside) = await at(
        FormFactor.desktop,
        const Size(1280, 800),
      );
      expect(beside.left, greaterThan(wide.right));
      expect(beside.top, lessThan(wide.bottom));
    });

    testWidgets('F6 moves the focus to the card on desktop; Escape closes', (
      t,
    ) async {
      final s = await _app(t);
      s.notices.post(_n('Arrival', onAction: (_) {}));
      await settle(t, 4);
      await pressKey(t, LogicalKeyboardKey.f6);
      expect(_focusLabel, 'notice action');
      await pressKey(t, LogicalKeyboardKey.escape);
      expect(_card, findsNothing);
      // A mouse closes it with its button.
      s.notices.post(_n('Dune'));
      await settle(t, 4);
      await t.tap(_dismiss);
      await settle(t, 4);
      expect(_card, findsNothing);
    });

    testWidgets('the action runs under the app navigator', (t) async {
      final s = await _app(t);
      final movie = (await s.library.movies().first).first;
      s.notices.post(
        InAppNotice(
          id: 'm',
          kind: InAppNoticeKind.library,
          title: (_) => movie.title,
          body: (l) => l.noticeNewMovie,
          onAction: (ctx) => Navigator.of(ctx).push(
            MaterialPageRoute<void>(
              builder: (_) => MovieDetailScreen(item: movie),
            ),
          ),
        ),
      );
      await settle(t, 4);
      expect(find.text(en.noticeOpen), findsOneWidget);
      await t.tap(_action);
      await settle(t, 8);
      expect(_card, findsNothing);
      expect(find.byType(MovieDetailScreen), findsOneWidget);
    });

    testWidgets('phone: across the top, swipe up closes', (t) async {
      final s = await _app(
        t,
        ff: FormFactor.phone,
        size: const Size(390, 844),
        dpr: 2,
      );
      s.notices.post(_n('Dune', body: 'New movie in the library'));
      await settle(t, 4);
      final box = t.getRect(_card);
      expect(box.left, lessThan(20));
      expect(box.right, greaterThan(370));
      await t.drag(_card, const Offset(0, -80));
      await settle(t, 4);
      expect(_card, findsNothing);
    });

    testWidgets('BUG-480: a quick flick up closes it too', (t) async {
      final s = await _app(
        t,
        ff: FormFactor.phone,
        size: const Size(390, 844),
        dpr: 2,
      );
      s.notices.post(_n('Dune', body: 'New movie in the library'));
      await settle(t, 4);
      // A flick may come as two events at once: no speed to go by, and most
      // of its way is behind when it is recognised.
      final g = await t.startGesture(t.getCenter(_card));
      await g.moveBy(const Offset(0, -30));
      await g.moveBy(const Offset(0, -14));
      await g.up();
      await settle(t, 4);
      expect(_card, findsNothing);
    });

    // BUG-480: a page of «New in the library» turned by a finger, and the
    // card went away a moment later.
    testWidgets('phone: a touch gives the card its time again', (t) async {
      final s = await _app(
        t,
        ff: FormFactor.phone,
        size: const Size(390, 844),
        dpr: 2,
      );
      final n = _n('Dune', body: 'New movie in the library');
      s.notices.post(n);
      await settle(t, 4);
      final most = n.duration * .8;
      await t.pump(most);
      final finger = await t.startGesture(
        t.getTopLeft(_card) + const Offset(60, 20),
      );
      await finger.up();
      await t.pump(most);
      expect(_card, findsOneWidget);
      await t.pump(n.duration * .4);
      await settle(t, 4);
      expect(_card, findsNothing);
    });

    testWidgets('Reduce Motion: no slide, the card is there at once', (
      t,
    ) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final s = await _app(t);
      s.notices.post(_n('Instant'));
      await t.pump();
      await t.pump();
      final fades = t.widgetList<FadeTransition>(
        find.ancestor(of: _card, matching: find.byType(FadeTransition)),
      );
      expect(fades, isNotEmpty);
      expect(fades.first.opacity.value, 1);
      final slides = t.widgetList<SlideTransition>(
        find.ancestor(of: _card, matching: find.byType(SlideTransition)),
      );
      expect(slides.first.position.value, Offset.zero);
    });

    testWidgets('screen readers: a live region with a dismiss action, an '
        'announcement off Android, and more time', (t) async {
      final semantics = t.ensureSemantics();
      final s = await _app(t);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      try {
        s.notices.post(_n('Arrival', body: 'Downloaded'));
        await settle(t, 4);
        expect(
          t.getSemantics(_card),
          isSemantics(isLiveRegion: true, hasDismissAction: true),
        );
        final said = t.takeAnnouncements();
        expect(said.map((a) => a.message), contains('Arrival. Downloaded'));
        // Three times the usual time.
        await t.pump(InAppNotice.defaultDuration * 2);
        await settle(t, 2);
        expect(_card, findsOneWidget);
        await t.pump(InAppNotice.defaultDuration);
        await settle(t, 4);
        expect(_card, findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
        t.platformDispatcher.clearAccessibilityFeaturesTestValue();
        semantics.dispose();
      }
    });
  });

  group('events', () {
    testWidgets('another device starts a title: Resume here', (t) async {
      final sync = FakeDeviceSync.demo();
      final s = await _app(t, sync: sync, locale: const Locale('ru'));
      final movie = (await s.library.movies().first).first;
      final tv = sync.devices().firstWhere((d) => d.kind == SyncDeviceKind.tv);
      sync.receiveTakeover(deviceId: tv.id, itemId: movie.id);
      await settle(t, 4);
      expect(_card, findsOneWidget);
      expect(find.text(movie.title), findsWidgets);
      expect(find.text(ru.noticeHandoffBody(tv.name)), findsOneWidget);
      expect(find.text(ru.noticeResumeHere), findsOneWidget);
    });

    testWidgets('new titles after a scan; nothing for what was there', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final s = await demoServices(empty: true);
      await s.completeOnboarding();
      await t.pumpWidget(testApp(s));
      await settle(t);
      expect(_card, findsNothing);
      await s.library.addSource(
        const MediaSource(
          id: 'src-new',
          kind: SourceKind.localFolder,
          name: 'Films',
          path: '/media',
        ),
      );
      await t.runAsync(() => s.library.scan(sourceId: 'src-new').drain<void>());
      await settle(t, 6);
      expect(_card, findsOneWidget);
      expect(find.textContaining(en.noticeNewInLibrary), findsOneWidget);
      // The same scan again finds nothing new.
      s.notices.clear();
      await t.runAsync(() => s.library.scan(sourceId: 'src-new').drain<void>());
      await settle(t, 6);
      expect(_card, findsNothing);
    });
  });

  // BUG-319: a scan names a title by its file; the metadata comes later.
  group('the banner of new titles follows their metadata', () {
    LibraryItem film(
      String id, {
      String? name,
      bool art = false,
      int day = 1,
    }) => LibraryItem(
      id: id,
      kind: ItemKind.movie,
      title: name ?? id,
      filePath: '/media/$id.mkv',
      addedAt: DateTime(2040, 1, day),
      posterUrl: art ? '${kDemoArtScheme}poster/$id' : null,
    );
    Future<AppServices> emptyApp(WidgetTester t) async {
      setSurface(t, const Size(1280, 800));
      final s = await demoServices(empty: true);
      await s.completeOnboarding();
      await t.pumpWidget(testApp(s));
      await settle(t);
      return s;
    }

    List<String> pages(AppServices s) => [
      for (final m in s.notices.current?.media ?? const <NoticeMedia>[])
        m.item.title,
    ]..sort();

    testWidgets('every page gets its name, not only the first', (t) async {
      final s = await emptyApp(t);
      final library = s.library as FakeLibrary
        ..addItems([film('dracula', art: true), film('freaks')]);
      await settle(t, 4);
      expect(pages(s), ['dracula', 'freaks']);
      final id = s.notices.current!.id;
      library.replaceItem(film('freaks', name: 'Уродцы', art: true));
      await settle(t, 4);
      expect(pages(s), ['dracula', 'Уродцы']);
      expect(s.notices.current!.id, id);
      // Closed: what comes later does not bring it back.
      s.notices.dismiss();
      library.replaceItem(film('dracula', name: 'Дракула', art: true));
      await settle(t, 4);
      expect(s.notices.current, isNull);
    });

    testWidgets('a show of new episodes too', (t) async {
      final s = await emptyApp(t);
      LibraryItem show(String name) => LibraryItem(
        id: 'dragnet',
        kind: ItemKind.show,
        title: name,
        filePath: '/media/dragnet',
      );
      final library = s.library as FakeLibrary
        ..addItems([
          show('dragnet'),
          LibraryItem(
            id: 'dragnet-1',
            kind: ItemKind.episode,
            title: 'Episode 1',
            showId: 'dragnet',
            season: 1,
            episode: 1,
            filePath: '/media/dragnet/1.mkv',
            addedAt: DateTime(2040),
            posterUrl: '${kDemoArtScheme}poster/dragnet-1',
          ),
        ]);
      await settle(t, 4);
      expect(pages(s), ['dragnet']);
      library.replaceItem(show('Облава'));
      await settle(t, 4);
      expect(pages(s), ['Облава']);
    });

    testWidgets('titles found while it waits for artwork join it', (t) async {
      final s = await emptyApp(t);
      final library = s.library as FakeLibrary..addItems([film('dracula')]);
      await t.pump();
      expect(s.notices.current, isNull);
      library.addItems([film('freaks', day: 2)]);
      await t.pump();
      library.replaceItem(film('dracula', name: 'Дракула', art: true));
      await settle(t, 10);
      expect(pages(s), ['freaks', 'Дракула']);
    });
  });

  group('screenshots', () {
    InAppNotice episode(AppLocalizations l) => InAppNotice(
      id: 'shot-episode',
      kind: InAppNoticeKind.library,
      title: (_) => 'Severance', // l10n-ignore
      body: (l) => l.noticeNewEpisode('S2 E7 Chikhai Bardo'), // l10n-ignore
      onAction: (_) {},
    );

    testWidgets('phone', (t) async {
      final s = await _app(
        t,
        ff: FormFactor.phone,
        size: const Size(390, 844),
        dpr: 2,
        locale: const Locale('ru'),
      );
      s.notices.post(episode(ru));
      await settle(t, 6);
      expect(_card, findsOneWidget);
      await capture(t, '01-phone-new-episode');
    });

    testWidgets('desktop', (t) async {
      final s = await _app(t, locale: const Locale('ru'));
      s.notices
        ..post(
          InAppNotice(
            id: 'shot-handoff',
            kind: InAppNoticeKind.handoff,
            title: (_) => 'Arrival', // l10n-ignore
            body: (l) => l.noticeHandoffBody('Living room TV'), // l10n-ignore
            actionLabel: (l) => l.noticeResumeHere,
            onAction: (_) {},
          ),
        )
        ..post(episode(ru));
      await settle(t, 6);
      expect(_card, findsOneWidget);
      await capture(t, '02-desktop-handoff');
    });

    testWidgets('Android TV', (t) async {
      final s = await _app(
        t,
        ff: FormFactor.tv,
        size: const Size(1920, 1080),
        locale: const Locale('ru'),
      );
      s.notices.post(
        InAppNotice(
          id: 'shot-live',
          kind: InAppNoticeKind.live,
          title: (l) => l.twitchLiveNotificationTitle('Northern Lights'),
          body: (_) => 'Speedrun night · Celeste', // l10n-ignore
          actionLabel: (l) => l.noticeWatch,
          onAction: (_) {},
        ),
      );
      await settle(t, 6);
      expect(_message, findsOneWidget);
      await capture(t, '04-tv-live');
    });
  });
}

String _title(AppLocalizations l) => 'x';
