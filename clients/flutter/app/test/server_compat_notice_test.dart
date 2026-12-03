// SPDX-License-Identifier: MPL-2.0
//
// PKG-001: the line of the compatibility advice on the server screens.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/screens/server_compat_notice.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final lang in ['ru', 'en', 'uk']) {
    test('advice lines in $lang', () {
      final l = lookupAppLocalizations(Locale(lang));
      String? text(ServerCompat c) => serverCompatText(l, c);

      expect(text(const ServerCompat(serverMajor: 1)), isNull);
      expect(
        text(
          const ServerCompat(
            serverMajor: 3,
            app: ServerCompatAdvice.updateApp,
            appVersion: '1.2.0',
          ),
        ),
        l.serverCompatUpdateApp('1.2.0'),
      );
      expect(
        text(
          const ServerCompat(serverMajor: 3, app: ServerCompatAdvice.updateApp),
        ),
        l.serverCompatUpdateAppAny,
      );
      expect(
        text(
          const ServerCompat(
            serverMajor: 0,
            app: ServerCompatAdvice.updateServer,
          ),
        ),
        l.serverCompatUpdateServer,
      );
      // The server's own check: only «update the server» is shown.
      expect(
        text(
          const ServerCompat(
            serverMajor: 1,
            server: ServerCompatAdvice.updateServer,
            serverAppVersion: '2.0.0',
          ),
        ),
        l.serverCompatServerOutdated('2.0.0'),
      );
      expect(
        text(
          const ServerCompat(
            serverMajor: 1,
            server: ServerCompatAdvice.aheadOfApps,
          ),
        ),
        isNull,
      );
    });
  }

  test('core codes map to the advice', () {
    expect(
      ServerCompatAdvice.fromCore('update_app'),
      ServerCompatAdvice.updateApp,
    );
    expect(
      ServerCompatAdvice.fromCore('ahead_of_apps'),
      ServerCompatAdvice.aheadOfApps,
    );
    expect(ServerCompatAdvice.fromCore('new'), ServerCompatAdvice.unknown);
    expect(ServerCompatAdvice.fromCore(null), ServerCompatAdvice.unknown);
  });
}
