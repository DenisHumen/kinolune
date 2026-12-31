// SPDX-License-Identifier: MPL-2.0
// BUG-157: a tap does not land on the row that just moved under the finger.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/widgets/format.dart';
import 'package:kinolune/widgets/shift_guard.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('taps wait a moment after the rows moved', (t) async {
    var taps = 0;
    Widget at(int revision) => MaterialApp(
      home: Scaffold(
        body: ShiftGuard(
          revision: revision,
          child: TextButton(onPressed: () => taps++, child: const Text('Row')),
        ),
      ),
    );
    await t.pumpWidget(at(0));
    await t.tap(find.text('Row'));
    expect(taps, 1);
    // Results that come as the screen opens: nobody has aimed yet.
    await t.pumpWidget(at(5));
    await t.tap(find.text('Row'));
    expect(taps, 2);
    taps = 1;
    await t.pump(ShiftGuard.pause);
    await t.pumpWidget(at(1));
    await t.tap(find.text('Row'), warnIfMissed: false);
    expect(taps, 1);
    await t.pump(ShiftGuard.pause);
    await t.tap(find.text('Row'));
    expect(taps, 2);
  });

  test("the app's own folder on an iPhone has a name, not a path", () {
    final l = lookupAppLocalizations(const Locale('en'));
    const box =
        '/var/mobile/Containers/Data/Application/'
        'B79CD862-61DC-4449-9D62-6D809EC97921';
    final here = l.devicesThisDeviceTag;
    expect(displayFilePath(l, '$box/Documents'), here);
    expect(
      displayFilePath(l, 'file://$box/Documents/Films/A'),
      '$here / Films / A',
    );
    expect(displayFilePath(l, '$box/Library/Application Support/x'), here);
    expect(displayFilePath(l, '/srv/media'), '/srv/media');
    // BUG-513: the memory of an Android phone, and the app's own folder.
    final phone = l.devicesThisDeviceTag;
    expect(
      displayFilePath(l, '/data/user/0/app.kinolune/app_flutter/Kinolune'),
      phone,
    );
    expect(displayFilePath(l, '/storage/emulated/0'), phone);
    expect(
      displayFilePath(l, '/storage/emulated/0/Movies/Family'),
      '$phone / Movies / Family',
    );
    expect(
      displayFilePath(l, '/storage/1A2B-3C4D/Films'),
      '/storage/1A2B-3C4D/Films',
    );
  });
}
