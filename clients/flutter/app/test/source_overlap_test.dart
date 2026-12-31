// SPDX-License-Identifier: MPL-2.0
//
// BUG-510: the same share or server is not taken into the library twice.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_overlap.dart';

import 'support/test_app.dart';

SourceOverlap? _of(
  SourceType type,
  String known,
  String again, {
  String? knownUser = 'anna',
  String? user = 'anna',
  String? knownName,
  String? name,
  List<String> alt = const [],
}) => networkOverlap(
  ManagedSource(
    id: '1',
    type: type,
    name: 'NAS',
    address: known,
    username: knownUser,
    lanName: knownName,
    altAddresses: alt,
  ),
  type: type,
  address: again,
  username: user,
  lanName: name,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the same place, however it is written', () {
    const within = SourceOverlap.within;
    const smb = SourceType.smb;
    expect(_of(smb, 'smb://nas/Media', 'smb://NAS:445/media/'), within);
    expect(_of(smb, 'smb://nas/media', 'smb://nas/media/Films'), within);
    expect(
      _of(smb, 'smb://nas/media/Films', 'smb://nas/media'),
      SourceOverlap.around,
    );
    // Another address of the computer, known by its name.
    expect(
      _of(
        smb,
        'smb://192.168.1.5/media',
        'smb://192.168.1.9/media',
        knownName: 'nas.local',
        name: 'NAS.local',
      ),
      within,
    );
    expect(
      _of(smb, 'smb://nas/a', 'smb://nas/a', knownUser: null, user: ''),
      within,
    );
    expect(
      _of(
        SourceType.webdav,
        'https://nas/dav/My%20films',
        'https://nas:443/dav/My films/',
      ),
      within,
    );
    // The whole server holds each of its folders.
    expect(_of(SourceType.sftp, 'sftp://nas/', 'sftp://nas/srv'), within);
    expect(
      _of(
        SourceType.jellyfin,
        'http://jf.local:8096',
        'https://jf.example',
        alt: ['https://jf.example/'],
      ),
      within,
    );
  });

  test('two places stay two places', () {
    const smb = SourceType.smb;
    expect(_of(smb, 'smb://nas/media', 'smb://nas/media2'), isNull);
    expect(_of(smb, 'smb://nas/media', 'smb://other/media'), isNull);
    // «homes» shows everybody their own folder.
    expect(
      _of(smb, 'smb://nas/homes', 'smb://nas/homes', user: 'oleh'),
      isNull,
    );
    expect(
      _of(SourceType.webdav, 'http://nas/dav', 'http://nas:81/dav'),
      isNull,
    );
    // Paths of a server that tells the case apart.
    expect(
      _of(SourceType.sftp, 'sftp://nas/Films', 'sftp://nas/films'),
      isNull,
    );
    // Playlists by a link: the part after «?» is what differs.
    expect(
      _of(SourceType.playlist, 'http://tv/get?u=1', 'http://tv/get?u=2'),
      isNull,
    );
    // A server under a path is no folder of the one at the root.
    expect(_of(SourceType.jellyfin, 'http://nas', 'http://nas/jf'), isNull);
    // Two cloud accounts nobody named.
    expect(
      _of(
        SourceType.gdrive,
        'gdrive://root',
        'gdrive://root',
        knownUser: null,
        user: null,
      ),
      isNull,
    );
  });

  test('a share is refused with the name of the source that has it', () async {
    final s = await demoServices(
      empty: true,
      sourceManager: FakeSourceManager.new,
    );
    SourceDraft share(String path, {bool scan = true}) => SourceDraft(
      type: SourceType.smb,
      name: 'Films at home',
      address: 'smb://nas.local/$path',
      username: 'anna',
      scanIntoLibrary: scan,
    );
    Matcher refused(SourceErrorCode code) => throwsA(
      isA<SourceException>()
          .having((e) => e.code, 'code', code)
          .having((e) => e.detail, 'detail', 'Films at home'),
    );
    final first = await s.createSource(share('media/films'));
    await expectLater(
      s.createSource(share('media/films')),
      refused(SourceErrorCode.alreadyAdded),
    );
    await expectLater(
      s.createSource(share('media')),
      refused(SourceErrorCode.holdsAdded),
    );
    // Only to look at files, and another share: both are fine.
    await s.createSource(share('media', scan: false));
    await s.createSource(share('music'));
    // A source is not in its own way.
    await s.updateSource(first.id, share('media/films/new'));
    expect(s.managedSources, hasLength(3));

    // A server that signed in by itself: the second one goes again.
    final ManagedSource twin = await s.sourceManager.create(share('music'));
    await expectLater(
      s.addedMediaServer(twin),
      refused(SourceErrorCode.alreadyAdded),
    );
    expect(s.managedSource(twin.id), isNull);
    expect(s.managedSources, hasLength(3));
  });
}
