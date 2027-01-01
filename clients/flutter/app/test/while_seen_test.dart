// SPDX-License-Identifier: MPL-2.0
//
// A page under the player does not read the library at every saved place.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/library/while_seen.dart';
import 'package:kinolune/services/app_services.dart';

import 'support/test_app.dart';

LibraryItem _item(String id) =>
    LibraryItem(id: id, kind: ItemKind.movie, title: id, filePath: '/m/$id');

void main() {
  testWidgets('a covered page reads once when it is seen again', (t) async {
    final library = FakeLibrary.items(const []);
    final services = await demoServices(library: library);
    final page = GlobalKey();
    Future<void> show({required bool seen}) async {
      await t.pumpWidget(
        Services(
          services: services,
          child: TickerMode(
            enabled: seen,
            child: SizedBox(key: page),
          ),
        ),
      );
      await t.pump();
      await t.pump();
    }

    await show(seen: true);
    var reads = 0;
    final got = <int>[];
    final sub = whileSeen(page.currentContext!, () {
      reads++;
      return library.movies();
    }).listen((items) => got.add(items.length));
    addTearDown(() => unawaited(sub.cancel()));
    await t.pump();
    await t.pump();
    expect((reads, got.last), (1, 0));

    // Covered, and nothing changed: nothing to read.
    await show(seen: false);
    await show(seen: true);
    expect(reads, 1);

    await show(seen: false);
    for (final id in ['a', 'b', 'c']) {
      library.addItems([_item(id)]);
      await t.pump();
      await t.pump();
    }
    expect(reads, 1);
    expect(got.last, lessThan(3), reason: 'read under the player');

    await show(seen: true);
    expect((reads, got.last), (2, 3));
  });

  testWidgets('a page over it that shows its list keeps it read', (t) async {
    final library = FakeLibrary.items(const []);
    final services = await demoServices(library: library);
    final page = GlobalKey();
    await t.pumpWidget(
      Services(
        services: services,
        child: TickerMode(enabled: false, child: SizedBox(key: page)),
      ),
    );
    final kept = ValueNotifier(true);
    addTearDown(kept.dispose);
    var last = -1;
    final sub = whileSeen(
      page.currentContext!,
      library.movies,
      kept: kept,
    ).listen((items) => last = items.length);
    addTearDown(() => unawaited(sub.cancel()));
    for (final id in ['a', 'b']) {
      library.addItems([_item(id)]);
      await t.pump();
      await t.pump();
    }
    expect(last, 2);
  });
}
