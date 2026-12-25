// SPDX-License-Identifier: MPL-2.0
//
// SUB-012, SYNC-022 live: the REAL app (`main()`) signs in to a running
// account backend, redeems a gift code, joins the other instance's family,
// turns cloud sync on; then the two are on different networks and a profile
// made on one appears on the other. Two instances run at once, one per role.
//
// Not for CI: run through tools/qa/cloud/app.py (it builds the app with
// `KINOLUNE_ACCOUNT_URL`, does the browser's part of the sign-in and takes
// the network between the two away). Environment:
//   PA_CLOUD_ROLE   `phone` or `tv`
//   PA_CLOUD_OUT    a folder both share: screenshots and the files they
//                   talk through
// The app's data dirs (XDG_*) must point at an empty directory.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/account/account_controller.dart';
import 'package:kinolune/account/account_screen.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/profiles/profiles_screen.dart';
import 'package:kinolune/screens/devices_screen.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/cloud_sync_controller.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

final _env = Platform.environment;
final _role = _env['PA_CLOUD_ROLE'] ?? '';
final _out = _env['PA_CLOUD_OUT'] ?? '';
const _profile = 'Анна';

void _log(String line) {
  // ignore: avoid_print
  print('CLOUD $_role $line');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('live: account, gift, cloud sync between two apps', (
    tester,
  ) async {
    expect(_out, isNotEmpty, reason: 'run tools/qa/cloud/app.py');
    final phone = _role == 'phone';
    var n = 0;

    Future<void> idle([int ms = 400]) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> shot(String name) async {
      await idle(700);
      final no = (++n).toString().padLeft(2, '0');
      final r = await Process.run('grim', ['$_out/$_role-$no-$name.png']);
      _log('SHOT $name ${r.exitCode == 0 ? 'ok' : r.stderr}');
    }

    Future<void> until(String what, bool Function() ok, {int secs = 60}) async {
      final end = DateTime.now().add(Duration(seconds: secs));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) {
          await shot('timeout');
          fail('timed out waiting for $what');
        }
        await idle(100);
      }
      _log('OK $what');
    }

    /// Files are how the two apps and the script talk.
    void tell(String name, String text) {
      File('$_out/$name.tmp')
        ..writeAsStringSync(text)
        ..renameSync('$_out/$name');
    }

    Future<String> hear(String name, {int secs = 120}) async {
      final f = File('$_out/$name');
      await until('file $name', f.existsSync, secs: secs);
      return f.readAsStringSync().trim();
    }

    Finder key(String k) => find.byKey(ValueKey(k));
    bool shown(Finder f) => f.evaluate().isNotEmpty;

    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f.first);
      await idle(250);
      await tester.tap(f.first);
      await idle(600);
    }

    /// Into the field itself: the test's keyboard does not reach an app that
    /// runs with the real one of the desktop.
    Future<void> type(String field, String text) async {
      final edit = find.descendant(
        of: key(field),
        matching: find.byType(EditableText),
      );
      tester.widget<EditableText>(edit.first).controller.text = text;
      await idle(400);
    }

    final errorBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = errorBuilder);
    unawaited(app.main(const []));
    await until(
      'app started',
      () =>
          shown(find.byType(OnboardingScreen)) || shown(find.byType(AppShell)),
      secs: 120,
    );
    final services = Services.read(
      tester.element(find.byType(MaterialApp).first),
    );
    if (shown(find.byType(OnboardingScreen))) {
      await services.preferences.write('onboarding_done', 'true');
      await tap(key('onboarding-skip'));
    }
    await until('shell', () => shown(find.byType(AppShell)));
    final shell = tester.state<AppShellState>(find.byType(AppShell));
    final nav = Navigator.of(tester.element(find.byType(AppShell)));
    Future<void> open(Widget screen) async {
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => screen)));
      await idle(1200);
    }

    Future<void> back() async {
      nav.pop();
      await idle(900);
    }

    // Settings → Account, as the user goes there.
    Future<void> openAccount() async {
      shell.select(Section.settings);
      await idle(1500);
      final slot = key('kinolune-plus-account');
      if (!shown(slot)) {
        await tester.scrollUntilVisible(
          slot,
          300,
          scrollable: find.byType(Scrollable).last,
        );
      }
      await tap(
        find.descendant(of: slot, matching: find.byType(SettingsTile)).first,
      );
    }

    final account = sharedAccountController(services.secureStore);
    final cloud = sharedCloudSyncController(services.sync, account);
    await openAccount();
    await until('account screen', () => shown(key('account-signed-out')));
    if (phone) await shot('signed-out');
    await tap(key('account-sign-in-google'));
    await until('the page', () => account.pendingUrl != null);
    if (phone) await shot('waiting-for-browser');
    tell(
      'signin-$_role',
      jsonEncode({'url': '${account.pendingUrl}', 'code': account.pendingCode}),
    );
    await until(
      'signed in',
      () => account.phase == AccountPhase.signedIn && !account.busy,
    );
    await shot('signed-in');

    if (phone) {
      await tap(key('account-gift'));
      await type(
        'account-gift-field',
        File('$_out/gift').readAsStringSync().trim(),
      );
      await shot('gift-code');
      await tap(key('account-gift-activate'));
      await until('Kinolune+', () => account.cloudAllowed);
      await shot('plus');
      tell('plus', '1');
    } else {
      await hear('plus');
      await tap(key('account-refresh'));
      await until('Kinolune+ here too', () => account.cloudAllowed);
    }
    await back();

    // The family: a code shown on one, typed on the other.
    await open(const DevicesScreen());
    // DSN-054: one button, its window asks which way.
    await tap(key('devices-add'));
    if (phone) {
      await tap(key('devices-show-code'));
      // Sources with a password: the question about them comes first.
      if (shown(key('devices-code-do'))) await tap(key('devices-code-do'));
      await until('a code', () => shown(key('devices-invite-code')));
      await shot('invite');
      final code = tester.widget<Text>(key('devices-invite-code')).data!;
      tell('invite', code.replaceAll(' ', ''));
    } else {
      await tap(key('devices-enter-code'));
      await type('devices-code', await hear('invite'));
      await tap(key('devices-connect'));
    }
    await until(
      'one family',
      () => services.sync.devices().length == 2,
      secs: 60,
    );
    await until('linked', () => shown(key('devices-linked-done')));
    await shot('family');
    await tap(key('devices-linked-done'));
    await back();

    await open(AccountScreen(controller: account, cloudSync: cloud));
    await tap(key('account-cloud-sync'));
    await until(
      'a round of cloud sync',
      () => cloud.state.lastSync != null && cloud.state.error == null,
    );
    await shot('cloud-on');

    // From here on there is no network between the two.
    tell('ready-$_role', '1');
    await hear('apart');
    await until(
      'the other is off the LAN',
      () => services.sync.devices().where((d) => d.online).length <= 1,
      secs: 90,
    );
    await back();
    if (phone) {
      await hear('tv-waits');
      await open(const ProfilesScreen());
      await tap(key('profiles-add'));
      await type('profile-name', _profile);
      await tap(key('profile-save'));
      tell('made', '${DateTime.now().millisecondsSinceEpoch}');
      await shot('profile-made');
      await hear('tv-has-it');
    } else {
      await open(const ProfilesScreen());
      await shot('profiles-before');
      tell('tv-waits', '1');
      await until(
        'the profile from the cloud',
        () => shown(find.text(_profile)),
        secs: 90,
      );
      final at = DateTime.now().millisecondsSinceEpoch;
      final made = int.parse(await hear('made'));
      _log('TIME the profile took ${at - made} ms');
      await shot('profiles-after');
      tell('tv-has-it', '${at - made}');
    }
    await back();
    await open(AccountScreen(controller: account, cloudSync: cloud));
    await shot('cloud-status');
    _log('DONE');
  }, timeout: const Timeout(Duration(minutes: 12)));
}
