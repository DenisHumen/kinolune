// SPDX-License-Identifier: MPL-2.0

// META-011: the dialog that tells the user an AniDB hash overrode a name.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/review/hash_notices.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' show CoreMatchNotice;

void main() {
  testWidgets('names the old and the new work and pops true', (t) async {
    final notices = [
      CoreMatchNotice(
        id: 1,
        path: '/Anime/[Grp] Dungeon Meshi - 05 [ABCD1234].mkv',
        provider: 'anidb',
        extId: '17617',
        oldTitle: 'Dungeon Meshi',
        newTitle: 'Sousou no Frieren',
        createdAtMs: 0,
      ),
      CoreMatchNotice(
        id: 2,
        path: '/Anime/unnamed.mkv',
        provider: 'anidb',
        extId: '17617',
        newTitle: 'Sousou no Frieren',
        createdAtMs: 0,
      ),
    ];
    bool? result;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  result = await showDialog<bool>(
                    context: context,
                    builder: (_) => HashNoticesDialog(notices: notices),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('Corrected by AniDB hash'), findsOneWidget);
    expect(
      find.text(
        'The name said «Dungeon Meshi», the hash says «Sousou no Frieren»',
      ),
      findsOneWidget,
    );
    // Without a title from the name, the file name stands in.
    expect(
      find.text(
        'The name said «unnamed.mkv», the hash says «Sousou no Frieren»',
      ),
      findsOneWidget,
    );
    await t.tap(find.byKey(const ValueKey('hash-notices-done')));
    await t.pumpAndSettle();
    expect(result, isTrue);
  });
}
