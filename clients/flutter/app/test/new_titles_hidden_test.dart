// SPDX-License-Identifier: MPL-2.0
//
// BUG-199: the card of new titles goes when one of them is not in the
// library any more (it moved to «Personal», maybe behind a password).

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

InAppNotice _card(LibraryItem item) => InAppNotice(
  id: 'new-${item.id}',
  kind: InAppNoticeKind.library,
  title: (_) => item.title,
  media: [NoticeMedia(item: item)],
);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a card of a title that became personal goes', (t) async {
    final personal = FakePersonalMedia.demo();
    setSurface(t, const Size(1280, 800));
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s));
    await settle(t);
    final movie = (await s.library.movies().first).first;
    s.notices
      ..post(_card(movie))
      // The library does not give an item that is personal now.
      ..post(
        _card(
          const LibraryItem(
            id: 'moved',
            kind: ItemKind.movie,
            title: 'Holiday',
            filePath: '/home/holiday.mp4',
          ),
        ),
      );
    await personal.createLibrary('Home');
    await settle(t);
    expect(s.notices.contains('new-moved'), isFalse);
    expect(s.notices.contains('new-${movie.id}'), isTrue);
    s.notices.clear();
    await settle(t);
  });
}
