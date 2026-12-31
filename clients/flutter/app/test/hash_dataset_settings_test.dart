// SPDX-License-Identifier: MPL-2.0

// META-022: Settings → Metadata, the open dataset of file hashes: loading
// and forgetting it, and the votes, saved only after the user read what is
// in the file and agreed.

import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/hash_dataset_settings.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/settings_tiles.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

class _Library extends FakeLibrary implements LibraryHashDataset {
  _Library() : super.demo(scanStepDelay: Duration.zero);

  int pairs = 0;
  int exports = 0;
  HashVotes votes = const HashVotes(
    text: 'votes',
    files: 12,
    votes: 10,
    open: 2,
  );

  @override
  Future<int> hashDatasetLength() async => pairs;

  @override
  Future<({int records, int matched})> importHashDataset(
    Uint8List bytes,
  ) async {
    if (utf8.decode(bytes) != 'dataset') throw const FormatException('bad');
    pairs = 5;
    return (records: 5, matched: 3);
  }

  @override
  Future<void> clearHashDataset() async => pairs = 0;

  @override
  Future<HashVotes> exportHashVotes() async {
    exports++;
    return votes;
  }
}

const _load = ValueKey('settings-hash-dataset-load');
const _forget = ValueKey('settings-hash-dataset-forget');
const _votes = ValueKey('settings-hash-votes');

void main() {
  setUpAll(loadAppFonts);

  Future<_Library> show(
    WidgetTester t, {
    String? picked,
    List<String>? saved,
    String? query,
  }) async {
    final library = _Library();
    final services = await demoServices(library: library);
    await t.pumpWidget(
      Services(
        services: services,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SettingsFound(
              query: query,
              child: HashDatasetSettings(
                pick: (_) async => picked == null ? null : utf8.encode(picked),
                save: (bytes, _) async {
                  saved?.add(utf8.decode(bytes));
                  return true;
                },
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return library;
  }

  testWidgets('a dataset is loaded from a file and forgotten', (t) async {
    final library = await show(t, picked: 'dataset');
    expect(find.text(en.settingsHashDatasetNone), findsOneWidget);
    expect(find.byKey(_forget), findsNothing);

    await t.tap(find.byKey(_load));
    await t.pumpAndSettle();
    expect(find.text(en.settingsHashDatasetPairs(5)), findsOneWidget);
    expect(find.text(en.settingsHashDatasetLoaded(3)), findsOneWidget);

    await t.tap(find.byKey(_forget));
    await t.pumpAndSettle();
    expect(library.pairs, 0);
    expect(find.text(en.settingsHashDatasetNone), findsOneWidget);
  });

  testWidgets('another file changes nothing and says so', (t) async {
    final library = await show(t, picked: 'a letter');
    await t.tap(find.byKey(_load));
    await t.pumpAndSettle();
    expect(library.pairs, 0);
    expect(find.text(en.settingsHashDatasetBad), findsOneWidget);
  });

  testWidgets('votes are saved only after the user agreed', (t) async {
    final saved = <String>[];
    await show(t, saved: saved);
    await t.tap(find.byKey(_votes));
    await t.pumpAndSettle();
    expect(find.text(en.settingsHashVotesInside(12)), findsOneWidget);
    expect(find.text(en.settingsHashVotesRisk), findsOneWidget);
    expect(find.text(en.settingsHashVotesOpen(2)), findsOneWidget);
    expect(find.text(en.settingsHashVotesNotSent), findsOneWidget);
    await t.tap(find.text(en.commonCancel));
    await t.pumpAndSettle();
    expect(saved, isEmpty);

    await t.tap(find.byKey(_votes));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('hash-votes-save')));
    await t.pumpAndSettle();
    expect(saved, ['votes']);
    expect(find.text(en.settingsHashVotesSaved), findsOneWidget);
  });

  testWidgets('with nothing confirmed there is no file', (t) async {
    final saved = <String>[];
    final library = await show(t, saved: saved);
    library.votes = const HashVotes(text: '', files: 0, votes: 0, open: 0);
    await t.tap(find.byKey(_votes));
    await t.pumpAndSettle();
    expect(find.text(en.settingsHashVotesNone), findsOneWidget);
    expect(find.byType(HashVotesDialog), findsNothing);
    expect(saved, isEmpty);
  });

  testWidgets('the search shows the row with its buttons or nothing', (
    t,
  ) async {
    for (final (query, found) in [
      ('anime database', false),
      (en.settingsHashVotesMake.toLowerCase(), true),
      (en.settingsHashDatasetTitle.toLowerCase(), true),
    ]) {
      await show(t, query: query);
      final n = found ? findsOneWidget : findsNothing;
      expect(find.text(en.settingsHashDatasetTitle), n, reason: query);
      expect(find.byKey(_load), n, reason: query);
      expect(find.byKey(_votes), n, reason: query);
    }
  });

  testWidgets('it is in the metadata settings, on a phone too', (t) async {
    for (final (name, size, form) in [
      ('desktop', const Size(1280, 900), FormFactor.desktop),
      ('phone', const Size(390, 844), FormFactor.phone),
    ]) {
      setSurface(t, size);
      final library = _Library()..pairs = 48210;
      final services = await demoServices(
        library: library,
        advancedSettings: true,
      );
      services.locale.value = const Locale('ru');
      await t.pumpWidget(
        testApp(services, formFactor: form, section: Section.settings),
      );
      await settle(t);
      await openSettingsGroup(t, 'library');
      final tile = find.byKey(const ValueKey('settings-hash-dataset'));
      await t.scrollUntilVisible(tile, 200, scrollable: settingsContent());
      await Scrollable.ensureVisible(t.element(tile), alignment: 0.4);
      await settle(t, 4);
      expect(tile, findsOneWidget);
      await capture(t, 'hash-dataset-$name');
      await t.tap(find.byKey(_votes));
      await settle(t, 4);
      expect(library.exports, 1);
      await capture(t, 'hash-votes-$name');
      await t.pumpWidget(const SizedBox());
    }
  });
}
