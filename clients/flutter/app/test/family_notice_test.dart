// SPDX-License-Identifier: MPL-2.0
//
// BUG-072: «Найдено ваше устройство „…“» as a system notification. Another
// Kinolune device that is not joined yet gets one notification, not one
// per look; one more only once it turns out to have the same media source.
// «Не сейчас» on the Home banner keeps it quiet for the week, a joined
// device never notifies, and only network sources are handed to the core
// for the hashed marks (the hashing is tested in pa-sync).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/sources/server_notice.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/sync/family_notice.dart';

final _now = DateTime(2026, 12, 10, 12);

({FakeDeviceSync me, FakeDeviceSync other, FakeSyncLan lan}) _lan() {
  final lan = FakeSyncLan();
  return (
    me: FakeDeviceSync(
      id: 'laptop',
      name: 'Laptop',
      kind: SyncDeviceKind.desktop,
      lan: lan,
    ),
    other: FakeDeviceSync(
      id: 'tv',
      name: 'Living room TV',
      kind: SyncDeviceKind.tv,
      lan: lan,
    ),
    lan: lan,
  );
}

({FamilyNotices notices, List<FamilyNotice> shown}) _notices(
  DeviceSync sync,
  MemoryPreferences prefs, {
  List<String> sources = const [],
  bool showWorks = true,
}) {
  final shown = <FamilyNotice>[];
  return (
    notices: FamilyNotices(
      sync: sync,
      preferences: prefs,
      sourceAddresses: () async => sources,
      clock: () => _now,
      show: (n) async {
        if (!showWorks) return false;
        shown.add(n);
        return true;
      },
    ),
    shown: shown,
  );
}

void main() {
  test('one notification per device found, not one per look', () async {
    final (:me, :other, :lan) = _lan();
    final prefs = MemoryPreferences();
    final (:notices, :shown) = _notices(me, prefs);

    expect(await notices.check(), isTrue);
    expect(shown.single.device, 'Living room TV');
    expect(shown.single.sameSource, isFalse);
    expect(await notices.check(), isFalse);
    expect(shown, hasLength(1));

    // Remembered across restarts (the preferences).
    final again = _notices(me, prefs);
    expect(await again.notices.check(), isFalse);

    // A second device of the user: one more.
    FakeDeviceSync(
      id: 'phone',
      name: 'Pixel',
      kind: SyncDeviceKind.phone,
      lan: lan,
    );
    expect(await notices.check(), isTrue);
    expect(shown.last.device, 'Pixel');
  });

  test('the same source: said once, also after a first plain notice', () async {
    final (:me, :other, lan: _) = _lan();
    final prefs = MemoryPreferences();
    final (:notices, :shown) = _notices(
      me,
      prefs,
      sources: ['smb://nas/movies', '/home/me/Videos'],
    );
    expect(await notices.check(), isTrue);
    expect(shown.single.sameSource, isFalse);
    // Only network sources reach the core.
    expect(me.sourceMarks, {'smb://nas/movies'});

    await other.setSourceMarks(['smb://NAS/Movies']);
    expect(await notices.check(), isTrue);
    expect(shown.last.sameSource, isTrue);
    expect(shown.last.device, 'Living room TV');
    expect(await notices.check(), isFalse);
    expect(shown, hasLength(2));
  });

  test('«Не сейчас» keeps it quiet for the week, then it speaks', () async {
    final (:me, other: _, lan: _) = _lan();
    final prefs = MemoryPreferences();
    final week = _now.add(const Duration(days: 7)).millisecondsSinceEpoch;
    prefs.values[Preferences.familyOfferSnoozedUntil] = '$week';
    final (:notices, :shown) = _notices(me, prefs);
    expect(await notices.check(), isFalse);
    expect(shown, isEmpty);

    prefs.values[Preferences.familyOfferSnoozedUntil] =
        '${_now.millisecondsSinceEpoch - 1}';
    expect(await notices.check(), isTrue);
  });

  test('a joined device and unavailable sync never notify', () async {
    final (:me, :other, lan: _) = _lan();
    final prefs = MemoryPreferences();
    final (:notices, :shown) = _notices(me, prefs);
    final invite = await other.invite();
    await me.join(invite.code);
    expect(me.paired, isTrue);
    expect(await notices.check(), isFalse);

    final off = _notices(const NoDeviceSync(), prefs);
    expect(await off.notices.check(), isFalse);
    expect([...shown, ...off.shown], isEmpty);
  });

  test('a notification that could not be shown is tried again', () async {
    final (:me, other: _, lan: _) = _lan();
    final prefs = MemoryPreferences();
    final failing = _notices(me, prefs, showWorks: false);
    expect(await failing.notices.check(), isFalse);
    final working = _notices(me, prefs);
    expect(await working.notices.check(), isTrue);
  });

  test('BUG-155: nothing while the user looks at the app', () async {
    final (:me, other: _, lan: _) = _lan();
    var front = true;
    final shown = <FamilyNotice>[];
    final notices = FamilyNotices(
      sync: me,
      preferences: MemoryPreferences(),
      sourceAddresses: () async => const [],
      inFront: () => front,
      show: (n) async {
        shown.add(n);
        return true;
      },
    );
    expect(await notices.check(), isFalse);
    front = false;
    expect(await notices.check(), isTrue);
    expect(shown, hasLength(1));
  });

  test('told while the app was closed: not told again by the app', () async {
    final (:me, :other, lan: _) = _lan();
    final dir = Directory.systemTemp.createTempSync('family_notice');
    addTearDown(() => dir.deleteSync(recursive: true));
    final seen = ServerNoticeSeen.inDir(dir.path);
    final family = (await me.familiesNearby()).single.familyId;
    final shown = <FamilyNotice>[];
    FamilyNotices notices() => FamilyNotices(
      sync: me,
      preferences: MemoryPreferences(),
      sourceAddresses: () async => ['smb://nas/movies'],
      shown: seen,
      show: (n) async {
        shown.add(n);
        return true;
      },
    );
    // What the agent on Linux and the check on Android write.
    await seen.mark(familySeenKey(family));
    expect(await notices().check(), isFalse);
    // The same source found later is still worth a word.
    await other.setSourceMarks(['smb://NAS/Movies']);
    expect(await notices().check(), isTrue);
    expect(shown.single.sameSource, isTrue);
  });

  test('what the app told is known to the closed-app check', () async {
    final (:me, other: _, lan: _) = _lan();
    final dir = Directory.systemTemp.createTempSync('family_notice');
    addTearDown(() => dir.deleteSync(recursive: true));
    final seen = ServerNoticeSeen.inDir(dir.path);
    final family = (await me.familiesNearby()).single.familyId;
    final notices = FamilyNotices(
      sync: me,
      preferences: MemoryPreferences(),
      sourceAddresses: () async => const [],
      shown: seen,
      show: (_) async => true,
    );
    expect(await notices.check(), isTrue);
    expect(await seen.isSeen('fam-$family'), isTrue);
  });

  test('a joined device still hands over its marks', () async {
    final (:me, :other, lan: _) = _lan();
    await me.join((await other.invite()).code);
    final (:notices, :shown) = _notices(
      me,
      MemoryPreferences(),
      sources: ['smb://nas/movies'],
    );
    expect(await notices.check(), isFalse);
    expect(me.sourceMarks, {'smb://nas/movies'});
    expect(shown, isEmpty);
  });

  test('the tap link opens the join offer only', () {
    expect(isFamilyNoticeLink(kFamilyNoticeLink), isTrue);
    expect(isFamilyNoticeLink('$kFamilyNoticeLink?a=open'), isTrue);
    expect(isFamilyNoticeLink('kinolune://setup?server=x'), isFalse);
    expect(isFamilyNoticeLink('twitch/channel/x'), isFalse);
    // From outside: the agent on Linux starts the app with it.
    expect(AppLink.parse(kFamilyNoticeLink), isA<FamilyJoinLink>());
    expect(AppLink.parse('kinolune://family/other'), isNull);
  });
}
