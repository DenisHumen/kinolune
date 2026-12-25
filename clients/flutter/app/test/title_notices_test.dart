// SPDX-License-Identifier: MPL-2.0
//
// EXT-003: system notifications about titles (iOS, and through it the
// watch): a download that is ready and the episode the user waits for, with
// the privacy rule of the watch library.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notice_feeds.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/notices/title_notices.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/live_notifications.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

class _Recorder implements Notifier {
  final titles = <TitleNotice>[];
  final prepared = <InAppNoticeKind>[];

  @override
  bool post(InAppNotice notice) => true;

  @override
  Future<void> show(SystemNotice notice) async => titles.add(notice.item!);

  @override
  Future<void> cancel(InAppNoticeKind kind) async {}

  @override
  Future<bool> prepare(InAppNoticeKind kind) async {
    prepared.add(kind);
    return true;
  }
}

final _t0 = DateTime(2026, 11, 1);

const _film = LibraryItem(
  id: 'm1',
  kind: ItemKind.movie,
  title: 'Harbor Lights',
  filePath: '/media/harbor.mkv',
  durationMs: 6000000,
);

const _track = LibraryItem(
  id: 't1',
  kind: ItemKind.track,
  title: 'Film song',
  filePath: '/media/song.flac',
);

LibraryItem _show(int n) => LibraryItem(
  id: 's$n',
  kind: ItemKind.show,
  title: 'Paper Coast $n',
  filePath: '/media/show$n',
);

LibraryItem _episode(int show, int n) => LibraryItem(
  id: 'e${show}x$n',
  kind: ItemKind.episode,
  title: 'Part $n',
  showId: 's$show',
  season: 1,
  episode: n,
  filePath: '/media/show$show/$n.mkv',
  durationMs: 3000000,
  addedAt: _t0.add(Duration(hours: show * 100 + n)),
);

Progress _seen(String id) => Progress(
  itemId: id,
  positionMs: 0,
  durationMs: 3000000,
  updatedAt: _t0,
  watched: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppServices s;
  late _Recorder out;
  late TitleNotices notices;
  late bool away;

  Future<void> open({
    List<LibraryItem> items = const [_film, _track],
    List<Progress> progress = const [],
    FakeProfiles? profiles,
    FakeDeviceSync? sync,
    bool supported = true,
  }) async {
    away = true;
    out = _Recorder();
    s = await demoServices(
      library: FakeLibrary.items(items, progress: progress),
      profiles: profiles ?? FakeProfiles(),
      preferences: MemoryPreferences()
        ..values[Preferences.profilesPickerOnStart] = 'false',
      sync: sync,
      notifier: out,
    );
    s.locale.value = const Locale('en');
    addTearDown(s.dispose);
    notices = TitleNotices(s, supported: supported, away: () => away);
  }

  group('a download', () {
    test('its title, both buttons and a link with the scope', () async {
      await open();
      await notices.downloaded('m1', 'Harbor Lights');
      final n = out.titles.single;
      expect(n.title, 'Harbor Lights');
      expect(n.body, en.noticeDownloadOffline);
      expect(n.buttons, TitleButtons.tvAndLater);
      expect(n.quiet, isFalse);
      final link = Uri.parse(n.payload);
      expect(link.queryParameters['s'], matches(RegExp(r'^[0-9a-f]{16}$')));
      expect((AppLink.parse(n.payload)! as ItemLink).id, 'm1');
    });

    test('in front, or not on iOS: nothing', () async {
      await open();
      away = false;
      await notices.downloaded('m1', 'Harbor Lights');
      await open(supported: false);
      await notices.downloaded('m1', 'Harbor Lights');
      expect(out.titles, isEmpty);
    });

    test('without a TV in the family only «In an hour»', () async {
      await open(
        sync: FakeDeviceSync(
          id: 'kphone',
          name: 'Phone',
          kind: SyncDeviceKind.phone,
        ),
      );
      await notices.downloaded('m1', 'Harbor Lights');
      expect(out.titles.single.buttons, TitleButtons.later);
    });

    test('the second one takes the place of the first', () async {
      await open();
      await notices.downloaded('m1', 'Harbor Lights');
      // Seen twice: as a job and as a copy.
      await notices.downloaded('m1', 'Harbor Lights');
      expect(out.titles, hasLength(1));
      await notices.downloaded('t1', 'Film song');
      final n = out.titles.last;
      expect(n.id, out.titles.first.id);
      expect(n.title, en.noticeDownloadsOffline(2));
      expect(n.buttons, TitleButtons.none);
      expect(AppLink.parse(n.payload), isA<DownloadsLink>());
      // The user looked: a new count.
      notices.cameBack();
      await notices.downloaded('m1', 'Harbor Lights');
      expect(out.titles.last.title, 'Harbor Lights');
    });

    test('a track has no buttons', () async {
      await open();
      await notices.downloaded('t1', 'Film song');
      expect(out.titles.single.title, 'Film song');
      expect(out.titles.single.buttons, TitleButtons.none);
    });

    test('titles that may not leave the app are not named', () async {
      // The active profile of the demo has its own PIN.
      await open(profiles: FakeProfiles.demo());
      expect(s.profileControl.mayLeaveApp, isFalse);
      await notices.downloaded('m1', 'Harbor Lights');
      final withPin = out.titles.single;
      await open();
      // Behind the password of «Personal»: the library does not give it.
      await notices.downloaded('m7', 'Harbor Lights');
      for (final n in [withPin, out.titles.single]) {
        expect(n.title, en.noticeDownloadOffline);
        expect(n.body, isNull);
        expect(n.buttons, TitleButtons.none);
        expect(n.payload, kDownloadsLink);
      }
    });

    test('the quiet hours', () async {
      await open();
      final now = demoNow.toLocal(), at = now.hour * 60 + now.minute;
      await s.liveNotifications.setQuietHours(
        LiveQuietHours(on: true, from: at, to: (at + 60) % (24 * 60)),
      );
      await notices.downloaded('m1', 'Harbor Lights');
      expect(out.titles.single.quiet, isTrue);
    });

    test('the permission: once, and only in front', () async {
      await open();
      await notices.askOnce();
      expect(out.prepared, isEmpty);
      away = false;
      await notices.askOnce();
      await notices.askOnce();
      expect(out.prepared, [InAppNoticeKind.download]);
    });

    test('from the download queue', () async {
      final backend = FakeOfflineBackend();
      out = _Recorder();
      away = true;
      s = await demoServices(
        library: FakeLibrary.items(const [_film]),
        profiles: FakeProfiles(),
        preferences: MemoryPreferences()
          ..values[Preferences.profilesPickerOnStart] = 'false',
        offline: OfflineController(backend),
        notifier: out,
      );
      s.locale.value = const Locale('en');
      final feeds = NoticeFeeds(
        s,
        titles: TitleNotices(s, supported: true, away: () => away),
      )..start();
      await pumpEventQueue();
      away = false;
      await s.offline!.download(const OfflineTarget.item('m1'));
      await pumpEventQueue();
      expect(out.prepared, [InAppNoticeKind.download]);
      away = true;
      backend.advance(1);
      await s.offline!.refresh();
      await pumpEventQueue();
      expect(out.titles.single.buttons, TitleButtons.tvAndLater);
      feeds.dispose();
      s.dispose();
    });
  });

  group('a new episode', () {
    test('the one that is next', () async {
      await open(
        items: [_show(1), for (var n = 1; n <= 3; n++) _episode(1, n)],
        progress: [_seen('e1x1'), _seen('e1x2')],
      );
      await notices.episodes([_episode(1, 3)]);
      final n = out.titles.single;
      expect(n.title, 'Paper Coast 1');
      expect(n.body, contains('Part 3'));
      expect(n.buttons, TitleButtons.tvAndLater);
      expect((AppLink.parse(n.payload)! as ItemLink).id, 'e1x3');
      await notices.episodes([_episode(1, 3)]);
      expect(out.titles, hasLength(1), reason: 'told already');
    });

    test('not one that is not next, nor of a show never started', () async {
      await open(
        items: [
          _show(1),
          for (var n = 1; n <= 4; n++) _episode(1, n),
          _show(2),
          _episode(2, 1),
        ],
        progress: [_seen('e1x1')],
      );
      await notices.episodes([_episode(1, 4), _episode(2, 1)]);
      expect(out.titles, isEmpty);
    });

    test('a folder with 40 episodes: one', () async {
      final all = [for (var n = 1; n <= 41; n++) _episode(1, n)];
      await open(items: [_show(1), ...all], progress: [_seen('e1x1')]);
      await notices.episodes(all.skip(1).toList());
      expect(out.titles.single.body, contains('Part 2'));
    });

    test('at most three shows, the newest first', () async {
      await open(
        items: [
          for (var i = 1; i <= 5; i++) ...[
            _show(i),
            _episode(i, 1),
            _episode(i, 2),
          ],
        ],
        progress: [for (var i = 1; i <= 5; i++) _seen('e${i}x1')],
      );
      await notices.episodes([for (var i = 1; i <= 5; i++) _episode(i, 2)]);
      expect(
        [for (final n in out.titles) n.title],
        ['Paper Coast 5', 'Paper Coast 4', 'Paper Coast 3'],
      );
      expect({for (final n in out.titles) n.id}, hasLength(3));
    });

    test('a child, and a profile with a PIN: nothing', () async {
      for (final kid in [true, false]) {
        await open(
          items: [_show(1), _episode(1, 1), _episode(1, 2)],
          progress: [_seen('e1x1')],
          profiles: FakeProfiles.demo(kidActive: kid),
        );
        await notices.episodes([_episode(1, 2)]);
        expect(out.titles, isEmpty, reason: 'kid: $kid');
      }
    });
  });
}
