// SPDX-License-Identifier: MPL-2.0
//
// UI-044: plain-language errors. The coverage test reads the common codes
// of the core straight from `pa_runtime::error_codes`
// (core/crates/pa-runtime/src/error_code.rs) and checks that each one has
// a ru and an en sentence and an «Исправить» action; a code added to the
// core without words in the app fails here. Also: source errors get their
// action (a NAS that does not let us in → the source's form), the raw
// message is only under «Подробнее», and unknown codes fall back to the
// report.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/errors/friendly_errors.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import 'support/fake_nextcloud.dart';
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));
final ru = lookupAppLocalizations(const Locale('ru'));

/// The repository root, from the app's directory (where tests run).
Directory _repo() {
  var dir = Directory.current.absolute;
  while (!File('${dir.path}/core/crates/pa-runtime/Cargo.toml').existsSync()) {
    final up = dir.parent;
    if (up.path == dir.path) throw StateError('repository root not found');
    dir = up;
  }
  return dir;
}

/// The codes of `pub mod common` in `error_code.rs`, as listed in `ALL`.
List<String> coreCommonCodes() {
  final src = File('${_repo().path}/core/crates/pa-runtime/src/error_code.rs')
      .readAsStringSync();
  final start = src.indexOf('pub mod common {');
  if (start < 0) throw StateError('no `pub mod common` in error_code.rs');
  final body = src.substring(start, src.indexOf('\n}', start));
  final consts = {
    for (final m in RegExp(
      r'pub const ([A-Z_]+): &str = "([a-z0-9_]+)";',
    ).allMatches(body))
      m.group(1)!: m.group(2)!,
  };
  final all = RegExp(r'pub const ALL: &\[&str\] = &\[([^\]]*)\]')
      .firstMatch(body)!
      .group(1)!
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  if (!(all.toSet().containsAll(consts.keys) &&
      consts.keys.toSet().containsAll(all))) {
    throw StateError('`ALL` does not list every common code');
  }
  return [for (final name in all) consts[name]!];
}

void main() {
  setUpAll(loadAppFonts);
  group('coverage of pa_runtime::error_codes', () {
    final codes = coreCommonCodes();

    test('the core has the common codes', () {
      expect(codes.length, greaterThanOrEqualTo(15));
      expect(codes, containsAll(['not_found', 'unreachable', 'no_space']));
    });

    for (final code in codes) {
      test('$code has ru and en text and an action', () {
        expect(
          commonErrorFixes.containsKey(code),
          isTrue,
          reason: 'no action for $code in commonErrorFixes',
        );
        final e = knownErrorText(en, code);
        final r = knownErrorText(ru, code);
        expect(e, isNotNull, reason: 'no en text for $code');
        expect(r, isNotNull, reason: 'no ru text for $code');
        expect(e!.trim(), isNotEmpty);
        expect(r!.trim(), isNotEmpty);
        expect(r, isNot(e), reason: '$code is not translated');
        // The words never show the code itself.
        expect(e.contains(code), isFalse);
        expect(r.contains(code), isFalse);
        final fix = errorFixFor(code);
        expect(errorFixLabel(en, fix), isNotEmpty);
        expect(errorFixLabel(ru, fix), isNotEmpty);
        expect(errorFixHint(ru, fix), isNotEmpty);
      });
    }

    test('the app has no action for a code the core dropped', () {
      expect(commonErrorFixes.keys.toSet(), codes.toSet());
    });
  });

  test('every action has a ru and an en label and hint', () {
    for (final fix in ErrorFix.values) {
      for (final l in [en, ru]) {
        expect(errorFixLabel(l, fix), isNotEmpty);
        expect(errorFixHint(l, fix), isNotEmpty);
      }
    }
    expect(errorFixLabel(ru, ErrorFix.editSource), 'Исправить');
    expect(errorFixLabel(ru, ErrorFix.retry), 'Повторить');
  });

  test('a NAS that does not let us in opens its form', () {
    expect(sourceErrorFix(SourceErrorCode.authFailed), ErrorFix.editSource);
    expect(
      sourceErrorFix(SourceErrorCode.permissionDenied),
      ErrorFix.editSource,
    );
    expect(sourceErrorFix(SourceErrorCode.unreachable), ErrorFix.retry);
    expect(sourceErrorFix(SourceErrorCode.sourceMissing), ErrorFix.openSources);
    // Every source error has words and an action.
    for (final c in SourceErrorCode.values) {
      expect(sourceErrorText(ru, c), isNotEmpty);
      expect(errorFixHint(ru, sourceErrorFix(c)), isNotEmpty);
    }
  });

  test('domain codes and unknown codes', () {
    expect(errorText(ru, 'full'), ru.errorNoSpace);
    expect(errorFixFor('full'), ErrorFix.freeSpace);
    expect(errorText(en, 'unavailable'), en.errorUnreachable);
    // A code from a newer core: general words and the report.
    expect(errorText(ru, 'brand_new_code'), ru.errorUnknown);
    expect(errorFixFor('brand_new_code'), ErrorFix.report);
  });

  test('errors of the core are shown by their code, never raw', () {
    const e = LibraryError(code: 'no_space', message: 'ENOSPC 0xC000007F');
    expect(errorCodeOf(e), 'no_space');
    expect(errorTextOf(ru, e), ru.errorNoSpace);
    expect(errorTextOf(ru, e).contains('0xC'), isFalse);
    expect(errorDetailOf(e), 'no_space: ENOSPC 0xC000007F');
    expect(
      errorTextOf(en, const SourcesError(code: 'unreachable', message: 'x')),
      en.errorUnreachable,
    );
    expect(errorTextOf(ru, const OfflineException('busy')), ru.errorBusy);
    expect(
      errorTextOf(ru, const SyncException(SyncErrorCode.other)),
      ru.errorSync,
    );
    expect(errorTextOf(ru, StateError('boom')), ru.errorInternal);
  });

  group('source card', () {
    Future<(AppServices, FakeSourceManager)> services() async {
      late FakeSourceManager manager;
      final s = await demoServices(
        sourceManager: (lib) => manager = FakeSourceManager(lib),
      );
      return (s, manager);
    }

    Future<void> open(
      WidgetTester t,
      AppServices s, {
      bool check = false,
    }) async {
      await t.pumpWidget(testApp(s));
      await settle(t, 4);
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      // ignore: unawaited_futures
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => SourcesScreen(checkOnOpen: check),
        ),
      );
      await settle(t, 6);
    }

    testWidgets('a certificate the NAS made itself is shown and trusted, a '
        'server without encryption is asked over http (BUG-475)', (t) async {
      setSurface(t, const Size(1280, 900));
      final (s, manager) = await services();
      s.nextcloud = FakeNextcloudLink();
      final nas = await s.createSource(
        const SourceDraft(
          type: SourceType.webdav,
          name: 'NAS',
          address: 'https://192.168.1.20:5006/video',
          username: 'anna',
        ),
      );
      Future<void> fails(String message) async {
        manager.nextError = SourceException(SourceErrorCode.other, message);
        await s.checkSource(nas.id).catchError((_) => nas.status);
        await settle(t, 4);
      }

      await fails(
        'source unavailable: /: untrusted TLS certificate: '
        'invalid peer certificate: UnknownIssuer',
      );
      await open(t, s);
      expect(find.text(en.sourcesErrorCertificateUnknown), findsOneWidget);
      final fix = find.byKey(ValueKey('source-fix-${nas.id}'));
      await t.ensureVisible(fix);
      await t.tap(fix);
      await settle(t, 6);
      expect(find.text(FakeNextcloudLink.fingerprintValue), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('source-trust')));
      await settle(t, 6);
      expect(
        s.managedSource(nas.id)!.tlsPin,
        FakeNextcloudLink.fingerprintValue,
      );
      expect(fix, findsNothing);

      await fails(
        'source unavailable: /: error sending request: client error '
        '(Connect): received corrupt message of type InvalidContentType',
      );
      expect(find.text(en.sourcesErrorNotEncrypted), findsOneWidget);
      expect(find.textContaining(en.availabilityStatusAvailable), findsNothing);
      await t.ensureVisible(fix);
      await t.tap(fix);
      await settle(t, 6);
      expect(
        s.managedSource(nas.id)!.address,
        'http://192.168.1.20:5006/video',
      );
      expect(fix, findsNothing);
    });

    testWidgets('another key of an SFTP server: no access, and one answer '
        'connects anew (BUG-477)', (t) async {
      setSurface(t, const Size(1280, 900));
      final (s, manager) = await services();
      final nas = await s.createSource(
        const SourceDraft(
          type: SourceType.sftp,
          name: 'Box',
          address: 'sftp://192.168.1.30/srv/media',
          username: 'anna',
          sshHostKey: 'ssh-ed25519 SHA256:old',
        ),
      );
      manager.nextError = const SourceException(
        SourceErrorCode.other,
        'authentication failed: host key changed',
      );
      await s.checkSource(nas.id).catchError((_) => nas.status);
      await open(t, s);
      final card = find.byKey(ValueKey('source-card-${nas.id}'));
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining(en.sourcesStatusNoAccess),
        ),
        findsOneWidget,
      );
      final fix = find.byKey(ValueKey('source-fix-${nas.id}'));
      await t.ensureVisible(fix);
      await t.tap(fix);
      await settle(t, 6);
      expect(find.text(en.sourcesHostKeyAgainTitle), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('source-host-key-again')));
      await settle(t, 6);
      expect(s.managedSource(nas.id)!.sshHostKey, isNot(contains('old')));
      expect(fix, findsNothing);
    });

    testWidgets('a source that answers again has no old error under it '
        '(BUG-514)', (t) async {
      setSurface(t, const Size(1280, 900));
      final library = _HoldingLibrary()..scanError = 'request timed out';
      final s = await demoServices(library: library);
      final source = s.managedSources.firstWhere((m) => m.scanIntoLibrary);
      unawaited(s.scan(sourceId: source.id));
      await settle(t, 6);
      await open(t, s);
      final card = find.byKey(ValueKey('source-card-${source.id}'));
      final trouble = find.descendant(
        of: card,
        matching: find.text(en.sourcesErrorTimedOut),
      );
      expect(trouble, findsOneWidget);
      await s.checkSource(source.id);
      await settle(t, 6);
      expect(trouble, findsNothing);
      // What an answer does not settle stays.
      library.scanError = 'authentication failed';
      unawaited(s.scan(sourceId: source.id));
      await settle(t, 6);
      await s.checkSource(source.id);
      await settle(t, 6);
      expect(
        find.descendant(of: card, matching: find.text(en.sourcesErrorAuth)),
        findsOneWidget,
      );
    });

    testWidgets('RSA allowed again: the check scans the source (BUG-617)', (
      t,
    ) async {
      setSurface(t, const Size(1280, 900));
      final library = _HoldingLibrary()..scanError = 'RSA keys are turned off';
      final s = await demoServices(library: library);
      final source = s.managedSources.firstWhere((m) => m.scanIntoLibrary);
      expect(
        classifySourceMessage(library.scanError!),
        SourceErrorCode.rsaDisabled,
      );
      unawaited(s.scan(sourceId: source.id));
      await settle(t, 6);
      library.scanError = null;
      await open(t, s, check: true);
      await settle(t, 6);
      expect(
        find.descendant(
          of: find.byKey(ValueKey('source-card-${source.id}')),
          matching: find.text(en.sourcesErrorRsaDisabled),
        ),
        findsNothing,
      );
      expect(s.sessionScans[source.id]?.error, isNull);
    });

    testWidgets('a playlist with nothing to play is no folder (BUG-512)', (
      t,
    ) async {
      setSurface(t, const Size(1280, 900));
      final library = _HoldingLibrary();
      final s = await demoServices(library: library);
      final source = await s.createSource(
        const SourceDraft(
          type: SourceType.playlist,
          name: 'films.m3u',
          address: 'https://cdn.example/films.m3u',
        ),
      );
      library.empty = source.id;
      unawaited(s.scan(sourceId: source.id));
      await settle(t, 6);
      await s.checkSource(source.id);
      await open(t, s);

      expect(find.text(en.sourcesHoldsNothingPlaylistHint), findsOneWidget);
      expect(
        find.byKey(ValueKey('source-other-folder-${source.id}')),
        findsNothing,
      );
    });

    testWidgets('a folder with nothing to play says so and offers another one '
        '(BUG-476)', (t) async {
      setSurface(t, const Size(1280, 900));
      final library = _HoldingLibrary();
      final s = await demoServices(library: library);
      final source = s.managedSources.firstWhere(
        (m) => m.type == SourceType.local && m.scanIntoLibrary,
      );
      library.empty = source.id;
      unawaited(s.scan(sourceId: source.id));
      await settle(t, 6);
      await s.checkSource(source.id);
      await open(t, s);

      expect(find.text(en.sourcesHoldsNothingHint), findsOneWidget);
      final other = find.byKey(ValueKey('source-other-folder-${source.id}'));
      await t.ensureVisible(other);
      await t.tap(other);
      await settle(t, 8);
      expect(find.text(en.sourcesEditTitle), findsWidgets);
    });

    testWidgets('a source just added comes into view, and a wrong address is '
        'called that (BUG-508)', (t) async {
      setSurface(t, const Size(390, 700));
      final (s, manager) = await services();
      for (var i = 0; i < 8; i++) {
        await s.createSource(
          SourceDraft(
            type: SourceType.webdav,
            name: 'NAS $i',
            address: 'https://192.168.1.$i:5006/video',
          ),
        );
      }
      await open(t, s);
      await t.tap(find.byKey(const ValueKey('sources-add')));
      await settle(t, 6);
      final kind = find.byKey(const ValueKey('source-place-playlist'));
      await t.ensureVisible(kind);
      await t.tap(kind);
      await settle(t, 6);
      await t.enterText(
        find.byKey(const ValueKey('source-url')),
        'http://192.168.1.9/list.m3u',
      );
      await t.tap(find.byKey(const ValueKey('source-submit')));
      await settle(t, 12);

      final added = s.managedSources.last;
      expect(added.type, SourceType.playlist);
      final row = find.byKey(ValueKey('source-card-${added.id}'));
      expect(t.getRect(row).top, inInclusiveRange(0, 600));

      manager.nextError = const SourceException(
        SourceErrorCode.pathNotFound,
        'not found: /list.m3u',
      );
      await s.checkSource(added.id).catchError((_) => added.status);
      await settle(t, 4);
      expect(find.text(en.sourcesErrorNoSuchAddress), findsOneWidget);
      expect(find.text(en.sourcesErrorPathNotFound), findsNothing);
    });

    testWidgets('a refused password: words, «Исправить» opens the form, the '
        'code only under «Подробнее»', (t) async {
      setSurface(t, const Size(1280, 900));
      final (s, manager) = await services();
      s.locale.value = const Locale('ru');
      final source = s.managedSources.first;
      manager.nextError = const SourceException(
        SourceErrorCode.authFailed,
        'authentication failed: NT_STATUS_LOGON_FAILURE 0xC000006D',
      );
      await s.checkSource(source.id).catchError((_) => source.status);
      await open(t, s);

      expect(find.text(ru.sourcesErrorAuth), findsOneWidget);
      // The raw status is folded away.
      expect(find.textContaining('0xC000006D'), findsNothing);
      final fix = find.byKey(ValueKey('source-fix-${source.id}'));
      expect(fix, findsOneWidget);
      expect(
        find.descendant(of: fix, matching: find.text(ru.errorFix)),
        findsOneWidget,
      );

      await t.tap(find.text(ru.sourcesErrorDetails).first);
      await settle(t, 4);
      expect(find.textContaining('0xC000006D'), findsOneWidget);

      await capture(t, '03-source-error-fix');
      await t.ensureVisible(fix);
      await t.tap(fix);
      await settle(t, 8);
      expect(find.byType(SourceForm), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}

/// A library in which the source [empty] holds no file.
class _HoldingLibrary extends FakeLibrary implements LibraryHoldings {
  _HoldingLibrary() : super.items(const []);

  String empty = '';
  String? scanError;

  @override
  Stream<ScanProgress> scan({String? sourceId}) => switch (scanError) {
    null => super.scan(sourceId: sourceId),
    final e => Stream.value(ScanProgress(phase: ScanPhase.done, error: e)),
  };

  @override
  Future<Map<String, SourceContents>> sourceHoldings() async => {
    empty: (files: 0, titles: const {}),
  };
}
