// SPDX-License-Identifier: MPL-2.0
import 'package:pa_library/pa_library.dart';
import 'package:test/test.dart';

void main() {
  for (final (folders, common) in <(List<String>, String)>[
    ([], ''),
    (['/srv/media/Music/One'], '/srv/media/Music/'),
    (['/srv/media/Music/A/One', '/srv/media/Music/B/Two'], '/srv/media/Music/'),
    // Whole names, not letters: «Live» and «Lost» share only the folder.
    (['/m/Live', '/m/Lost'], '/m/'),
    // A folder and the one in it: the outer one keeps its name.
    (['/m/Music', '/m/Music/One'], '/m/'),
    (['/m/One', 'smb://nas/share/Two'], ''),
    ([r'C:\Music\One', r'C:\Music\Two\CD1'], r'C:\Music\'),
    // `\` is a part of a name outside Windows.
    ([r'/m/a\b', r'/m/a\c'], '/m/'),
  ]) {
    test('$folders', () {
      expect(commonParentFolder(folders), common);
      for (final f in folders) {
        expect(f.substring(common.length), isNotEmpty);
      }
    });
  }
}
