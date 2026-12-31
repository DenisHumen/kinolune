// SPDX-License-Identifier: MPL-2.0
//
// SUB-048: when the notification extension of iOS has the key of pushes.
//   flutter test test/push_text_key_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/notices/push_text_key.dart';

void main() {
  late bool known;
  late bool allowed;
  late bool fails;
  late String? key;
  late List<String?> given;
  late PushTextKey text;

  setUp(() {
    known = allowed = true;
    fails = false;
    key = '1.aa';
    given = [];
    text = PushTextKey(
      known: () => known,
      allowed: () => allowed,
      key: () => key,
      give: (k) async {
        if (fails) throw StateError('locked');
        given.add(k);
      },
    );
  });

  test('nothing is taken away before the family and the profile are read', () {
    known = allowed = false;
    text.update();
    expect(given, isEmpty);
  });

  test('App Lock or a sign-out takes the key away, and it comes back', () {
    text.update();
    allowed = false;
    text.update();
    allowed = true;
    text.update();
    expect(given, ['1.aa', null, '1.aa']);
  });

  test('a new key replaces the old one, the same one is given once', () {
    text
      ..update()
      ..update();
    key = '2.bb';
    text.update();
    expect(given, ['1.aa', '2.bb']);
  });

  test('a key left by an earlier start is taken away', () {
    key = null;
    text.update();
    expect(given, [null]);
  });

  test('what the Keychain refused is given again', () async {
    fails = true;
    text.update();
    await Future<void>.delayed(Duration.zero);
    fails = false;
    text.update();
    expect(given, ['1.aa']);
  });
}
