// SPDX-License-Identifier: MPL-2.0
//
// SUB-042: the photo on the account page and in the card of Settings: who
// may change it where, what goes wrong in one line, the keys, a screen
// reader, narrow and wide windows, another account.
//   flutter test test/account_photo_test.dart

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/account/account_backend.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_entry.dart';
import 'package:kinolune/account/account_photo.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/account/photo_square.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/plus/plus_availability.dart';
import 'package:kinolune/profiles/profile_avatar.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/widgets/tv_idle.dart';
import 'package:material_ui/material_ui.dart';

import 'support/sign_in_backend.dart';
import 'support/test_app.dart' hide settle;
import 'support/test_app.dart' as app;

/// A backend that keeps photos ([known]; an older one does not).
class _Photos extends SignInBackend implements AccountAvatarSource {
  _Photos() {
    done = true;
  }

  bool known = true;

  /// Who signs in next.
  String id = 'acc-1';
  AccountProvider provider = AccountProvider.apple;
  AccountBan? ban;
  Uint8List? photo;
  int version = 0;

  /// The next change fails with this code.
  String? fails;

  /// Holds the next change back.
  Completer<void>? hold;
  final sent = <Uint8List>[];

  CloudAccount get _me => CloudAccount(
    id: id,
    provider: provider,
    email: 'mia.lindholm@example.org',
    ban: ban,
    avatars: known,
    avatarKey: photo == null ? null : 'k$version'.padRight(43, 'x'),
  );

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn r) async =>
      AccountSession(token: 't $id', account: _me);

  @override
  Future<CloudAccount> account(String token) async => _me;

  @override
  Future<Uint8List?> avatar(String token, String key) async => photo;

  Future<void> _change(String what) async {
    calls.add(what);
    await hold?.future;
    if (fails case final code?) {
      fails = null;
      throw AccountException(code);
    }
    version++;
  }

  @override
  Future<String> setAvatar(String token, Uint8List png) async {
    sent.add(png);
    await _change('photo');
    photo = png;
    return _me.avatarKey!;
  }

  @override
  Future<void> removeAvatar(String token) async {
    await _change('no photo');
    photo = null;
  }
}

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  late _Photos backend;
  late AccountController c;
  late Uint8List file;

  /// What the file window gives; it counts how often it was opened.
  late Future<Uint8List?> Function() pick;
  var picks = 0;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final r = ui.PictureRecorder();
    ui.Canvas(r).drawColor(const Color(0xFF3377AA), BlendMode.src);
    final image = await r.endRecording().toImage(40, 30);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    file = png!.buffer.asUint8List();
  });

  setUp(() {
    backend = _Photos();
    c = AccountController(
      backend: backend,
      store: MemorySecureStore(),
      entitlements: MemoryEntitlements(),
    );
    picks = 0;
    pick = () async => file;
  });

  /// Pictures are decoded and encoded outside the test's own clock.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await t.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> page(
    WidgetTester t, {
    Size size = const Size(1100, 900),
    bool tv = false,
    Locale locale = const Locale('en'),
  }) async {
    t.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(() => c.signIn(backend.provider, (_) async => true));
    Widget app = MaterialApp(
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: kLocalizationsDelegates,
      home: AccountScreen(
        controller: c,
        openUrl: (_) async => true,
        pickPhoto: (_) {
          picks++;
          return pick();
        },
      ),
    );
    if (tv) app = FormFactorScope(formFactor: FormFactor.tv, child: app);
    await t.pumpWidget(app);
    await settle(t);
  }

  Future<void> press(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(f);
    await settle(t);
  }

  testWidgets('no photo yet: one press opens the files, the photo is there', (
    t,
  ) async {
    await page(t);
    expect(_key('account-photo'), findsNothing);
    expect(find.byType(ProfileAvatar), findsOneWidget);
    expect(find.text('Choose a photo'), findsOneWidget);
    await press(t, _key('account-photo-edit'));
    expect(picks, 1);
    expect(_key('account-photo'), findsOneWidget);
    expect(find.text('Photo saved'), findsOneWidget);
    expect(find.text('Change photo'), findsOneWidget);
    // Small and square, whatever the file was.
    final codec = await t.runAsync(
      () => ui.instantiateImageCodec(backend.sent.single),
    );
    final image = (await t.runAsync(codec!.getNextFrame))!.image;
    expect((image.width, image.height), (kPhotoSide, kPhotoSide));
    // The rest of the page was not held up.
    expect(c.busy, isFalse);
  });

  testWidgets('with a photo the picture opens the same menu as the button', (
    t,
  ) async {
    backend.photo = file;
    await page(t);
    expect(_key('account-photo'), findsOneWidget);
    await press(t, _key('account-lamp'));
    expect(_key('account-photo-choose'), findsOneWidget);
    await press(t, _key('account-photo-remove'));
    expect(find.text('Remove the photo?'), findsOneWidget);
    await press(t, _key('account-photo-remove-cancel'));
    expect(backend.photo, isNotNull);

    await press(t, _key('account-photo-edit'));
    await press(t, _key('account-photo-remove'));
    await press(t, _key('account-photo-remove-confirm'));
    expect(backend.photo, isNull);
    expect(_key('account-photo'), findsNothing);
    expect(find.text('Photo removed'), findsOneWidget);
    expect(find.text('Choose a photo'), findsOneWidget);
  });

  testWidgets('with Google the question says that the photo stays away', (
    t,
  ) async {
    backend
      ..provider = AccountProvider.google
      ..photo = file;
    await page(t);
    await press(t, _key('account-photo-edit'));
    await press(t, _key('account-photo-remove'));
    expect(
      find.text('Signing in with Google again will not bring it back.'),
      findsOneWidget,
    );
  });

  testWidgets('by keys alone', (t) async {
    backend.photo = file;
    await page(t);
    for (var i = 0; i < 12 && !_holdsFocus('account-photo-edit'); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    expect(_holdsFocus('account-photo-edit'), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t);
    for (var i = 0; i < 4 && !_holdsFocus('account-photo-choose'); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(t);
    expect(picks, 1);
    expect(backend.sent, hasLength(1));
  });

  testWidgets('a screen reader hears a button and no picture', (t) async {
    final semantics = t.ensureSemantics();
    backend.photo = file;
    await page(t);
    expect(
      t.getSemantics(find.bySemanticsLabel('Change photo')),
      matchesSemantics(
        label: 'Change photo',
        isButton: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    semantics.dispose();
  });

  testWidgets('an old backend: no photo, no button, no error', (t) async {
    backend
      ..known = false
      ..photo = null;
    await page(t);
    expect(_key('account-signed-in'), findsOneWidget);
    expect(_key('account-photo-edit'), findsNothing);
    await press(t, _key('account-lamp'));
    expect(picks, 0);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a blocked account may only take its photo away', (t) async {
    backend
      ..ban = const AccountBan(reason: 'spam')
      ..photo = file;
    await page(t);
    expect(find.text('Remove photo'), findsOneWidget);
    await press(t, _key('account-photo-edit'));
    expect(_key('account-photo-choose'), findsNothing);
    await press(t, _key('account-photo-remove-confirm'));
    expect(backend.photo, isNull);
    // Nothing is left to do.
    expect(_key('account-photo-edit'), findsNothing);
  });

  testWidgets('a TV shows the photo and only takes it away', (t) async {
    await page(t, size: const Size(1920, 1080), tv: true);
    expect(_key('account-photo-edit'), findsNothing);
    backend
      ..photo = file
      ..version = 5;
    await t.runAsync(c.refresh);
    await settle(t);
    expect(_key('account-photo'), findsOneWidget);
    expect(find.text('Remove photo'), findsOneWidget);
    // The remote starts at the rows, the photo is above them.
    expect(_holdsFocus('account-photo-edit'), isFalse);
    for (var i = 0; i < 3 && !_holdsFocus('account-photo-edit'); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
    }
    expect(_holdsFocus('account-photo-edit'), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t);
    // It stands on the way out first.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await settle(t);
    expect(backend.photo, isNull);
    expect(picks, 0);
    // The button is gone, the remote stands on a row and not nowhere.
    final now = FocusManager.instance.primaryFocus!;
    expect(now, isNot(isA<FocusScopeNode>()));
    expect(now.context!.mounted, isTrue);
  });

  testWidgets('what goes wrong is one line, the old photo stays', (t) async {
    backend.photo = file;
    await page(t);
    Future<void> choose() async {
      await press(t, _key('account-photo-edit'));
      await press(t, _key('account-photo-choose'));
    }

    for (final (code, text) in [
      ('network', 'No connection to the account service'),
      ('rate_limited', 'The photo was changed too often. Try again later'),
      ('account_banned', 'Account blocked'),
      ('not_configured', 'Could not save the photo. Try again later'),
      ('server', 'Could not save the photo. Try again later'),
      ('denied', 'Could not save the photo. Try again later'),
    ]) {
      backend.fails = code;
      await choose();
      expect(find.text(text), findsOneWidget, reason: code);
      expect(_key('account-photo'), findsOneWidget);
    }
    expect(backend.photo, same(file));

    final sent = backend.sent.length;
    pick = () async => Uint8List.fromList(List.filled(40, 7));
    await choose();
    expect(
      find.text('This file cannot be opened. Choose a JPEG or PNG'),
      findsOneWidget,
    );
    pick = () async => throw const PhotoException(PhotoProblem.tooLarge);
    await choose();
    expect(
      find.text('This picture is too large. Choose a smaller one'),
      findsOneWidget,
    );
    pick = () async => throw PlatformException(code: 'no_window');
    await choose();
    expect(_key('account-photo-busy'), findsNothing);
    // Changed their mind: no word about it.
    ScaffoldMessenger.of(t.element(_key('account-signed-in')))
        .removeCurrentSnackBar();
    pick = () async => null;
    await choose();
    expect(find.byType(SnackBar), findsNothing);
    expect(backend.sent, hasLength(sent));
  });

  testWidgets('an ended session leads back to the sign-in', (t) async {
    await page(t);
    backend.fails = 'unauthorized';
    await press(t, _key('account-photo-edit'));
    expect(_key('account-signed-out'), findsOneWidget);
    expect(find.text('The session has ended. Sign in again.'), findsWidgets);
    expect(c.avatar.image, isNull);
  });

  testWidgets('while it is sent the button waits, the page does not', (
    t,
  ) async {
    await page(t);
    final hold = backend.hold = Completer<void>();
    await press(t, _key('account-photo-edit'));
    expect(_key('account-photo-busy'), findsOneWidget);
    await press(t, _key('account-photo-edit'));
    await press(t, _key('account-lamp'));
    expect(picks, 1);
    // Signing out does not wait for it, and nothing comes after it.
    await press(t, _key('account-sign-out'));
    expect(_key('account-signed-out'), findsOneWidget);
    hold.complete();
    await settle(t);
    expect(c.avatar.image, isNull);
    expect(find.text('Photo saved'), findsNothing);
  });

  testWidgets('another account while the files are open: nothing is sent', (
    t,
  ) async {
    await page(t);
    final chosen = Completer<Uint8List?>();
    pick = () => chosen.future;
    await press(t, _key('account-photo-edit'));
    await press(t, _key('account-sign-out'));
    backend.id = 'acc-2';
    await t.runAsync(() => c.signIn(backend.provider, (_) async => true));
    await settle(t);
    expect(c.account?.id, 'acc-2');
    chosen.complete(file);
    await settle(t);
    expect(backend.sent, isEmpty);
    expect(c.avatar.exists, isFalse);
    // The next account may choose its own.
    pick = () async => file;
    await press(t, _key('account-photo-edit'));
    expect(backend.sent, hasLength(1));
  });

  testWidgets('a photo changed on another device is there on opening', (
    t,
  ) async {
    await t.runAsync(() => c.signIn(backend.provider, (_) async => true));
    backend
      ..photo = file
      ..version = 5;
    expect(c.avatar.exists, isFalse);
    await t.pumpWidget(
      MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: AccountScreen(controller: c),
      ),
    );
    await settle(t);
    expect(_key('account-photo'), findsOneWidget);
    expect(c.busy, isFalse);
  });

  testWidgets('a photo that does not open leaves the disc of the person', (
    t,
  ) async {
    backend.photo = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0, 0, 0]);
    await page(t);
    expect(find.byType(ProfileAvatar), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('signed out, the photo is out of the image cache too', (t) async {
    backend.photo = file;
    await page(t);
    final image = c.avatar.image!;
    expect(imageCache.containsKey(image), isTrue);
    await t.runAsync(c.signOut);
    expect(imageCache.containsKey(image), isFalse);
    await settle(t);
    expect(find.byType(AccountPhoto), findsNothing);
  });

  for (final locale in ['en', 'ru', 'uk', 'en_XA']) {
    for (final size in const [
      Size(320, 640),
      Size(740, 360),
      Size(1600, 900),
    ]) {
      testWidgets('$locale fits ${size.width} × ${size.height}', (t) async {
        backend.photo = file;
        t.platformDispatcher.textScaleFactorTestValue = size.width < 400
            ? 1.6
            : 1;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final parts = locale.split('_');
        await page(
          t,
          size: size,
          locale: Locale(parts.first, parts.length > 1 ? parts[1] : null),
        );
        expect(t.takeException(), isNull);
        final button = t.getRect(_key('account-photo-edit'));
        expect(button.left, greaterThanOrEqualTo(0));
        expect(button.right, lessThanOrEqualTo(size.width));
        expect(button.height, greaterThanOrEqualTo(36));
        await press(t, _key('account-photo-edit'));
        expect(_key('account-photo-remove'), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  }

  // The whole app, with its glass and its letters. The images go to
  // $KINOLUNE_SCREENSHOTS_DIR when it is set (add --enable-impeller).
  for (final (name, ff, size) in const [
    ('phone', FormFactor.phone, Size(390, 844)),
    ('desktop', FormFactor.desktop, Size(1440, 900)),
    ('tv', FormFactor.tv, Size(960, 540)),
  ]) {
    testWidgets('in the app: the page and the card in Settings, $name', (
      t,
    ) async {
      await t.runAsync(loadAppFonts);
      plusAvailability = PlusAvailability(
        mode: PlusMode.sandbox,
        accountUrl: 'https://api.example.org',
        problems: const ['not on sale'],
        remoteEnabled: true,
      );
      debugSharedAccount = c;
      addTearDown(() {
        plusAvailability = PlusAvailability.fromBuild();
        debugSharedAccount = null;
      });
      app.setSurface(t, size);
      final s = await demoServices();
      await s.setLocale(const Locale('ru'));
      await t.pumpWidget(testApp(s, formFactor: ff));
      await app.settle(t, 20);
      await t.runAsync(() => c.signIn(backend.provider, (_) async => true));
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      Future<void> shot(String what) async {
        await settle(t);
        TvIdle.reset();
        await app.settle(t, 6);
        await capture(t, 'photo-$what-$name');
        expect(t.takeException(), isNull);
      }

      nav.push(
        MaterialPageRoute<void>(builder: (_) => AccountScreen(controller: c)),
      );
      await app.settle(t, 20);
      await shot('none');
      backend
        ..photo = await t.runAsync(_portrait)
        ..version = 3;
      await t.runAsync(c.refresh);
      await shot('page');
      await t.tap(_key('account-photo-edit'));
      await shot('menu');
      nav.pop();
      await app.settle(t, 10);

      nav
        ..pop()
        ..push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: SettingsScreen()),
          ),
        );
      await app.settle(t, 20);
      expect(
        find.descendant(
          of: find.byType(AccountCard),
          matching: _key('account-photo'),
        ),
        findsOneWidget,
      );
      await shot('settings');
      // Signed out elsewhere: the card loses it at once.
      await t.runAsync(c.signOut);
      await app.settle(t, 6);
      expect(_key('account-photo'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 6));
    });
  }

  test('no feature of Kinolune+ is shown by its code', () async {
    for (final locale in ['en', 'ru', 'uk']) {
      final l = await AppLocalizations.delegate.load(Locale(locale));
      for (final f in MemoryEntitlements().allFeatures()) {
        expect(featureName(l, f), isNot(contains('_')), reason: '$locale $f');
      }
    }
  });
}

/// Stands for a photo: a sky, a hill, somebody.
Future<Uint8List> _portrait() async {
  final r = ui.PictureRecorder();
  final p = Paint();
  ui.Canvas(r)
    ..drawColor(const Color(0xFF8FB8D8), BlendMode.src)
    ..drawCircle(
      const Offset(192, 520),
      260,
      p..color = const Color(0xFF3E6B4F),
    )
    ..drawCircle(
      const Offset(192, 330),
      110,
      p..color = const Color(0xFFB5452F),
    )
    ..drawCircle(
      const Offset(192, 165),
      70,
      p..color = const Color(0xFFE8B898),
    );
  final image = await r.endRecording().toImage(kPhotoSide, kPhotoSide);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  return png!.buffer.asUint8List();
}

/// Whether the focus is in the widget with [key].
bool _holdsFocus(String key) {
  final at = FocusManager.instance.primaryFocus?.context;
  var found = at?.widget.key == ValueKey(key);
  at?.visitAncestorElements((a) {
    found = found || a.widget.key == ValueKey(key);
    return !found;
  });
  return found;
}
