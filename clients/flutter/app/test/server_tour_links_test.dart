// SPDX-License-Identifier: MPL-2.0
//
// UI-058: the tour and the documents say the same. Its commands are those of
// the user guide and of the installer, its pages are in docs/dev/app-links.md,
// where CI looks whether they exist.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/sources/server_tour.dart';

String _read(String path) => File('../../../$path').readAsStringSync();

void main() {
  test('the commands are those of the guide and of the installer', () {
    for (final path in [
      for (final lang in ['en', 'ru', 'uk']) 'docs/user/$lang/13-server.md',
      'packaging/server/install-server.sh',
    ]) {
      final text = _read(path);
      expect(text, contains('$kServerInstallCommand\n'), reason: path);
      expect(text, contains('$kServerInstallServiceCommand\n'), reason: path);
    }
  });

  test('the setup code of Kinolune OS is where its server keeps it', () {
    final dir = RegExp('ALPHA_MEDIA_DATA_DIR=(.+)')
        .firstMatch(
          _read('distro/rootfs/usr/lib/systemd/system/alpha-media.service'),
        )![1]!
        .trim();
    final file = RegExp('SETUP_CODE_FILE: &str = "(.+)"')
        .firstMatch(_read('server/src/auth/mod.rs'))![1];
    expect(kOsSetupCodeCommand, 'sudo cat $dir/$file');
  });

  test('CI looks at every page the tour sends to', () {
    final listed = _read('docs/dev/app-links.md');
    for (final lang in ['en', 'ru', 'uk']) {
      for (final way in TourWay.values) {
        expect(listed, contains('<${way.more(lang)}>'), reason: way.name);
      }
    }
    expect(
      _read('.github/workflows/hygiene.yml'),
      contains('docs/dev/app-links.md'),
    );
  });

  test('another language gets the English page', () {
    expect(TourWay.linux.more('de'), TourWay.linux.more('en'));
  });
}
