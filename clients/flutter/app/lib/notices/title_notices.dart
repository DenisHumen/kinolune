// SPDX-License-Identifier: MPL-2.0
//
// System notifications about titles of the library (EXT-003, ADR-NNNN «watch
// notifications»): a download that is ready and the next episode of a show.
// Only on iOS and only while the app is not in front: there the banner says
// it. iOS passes them on to an Apple Watch, with their buttons; the buttons
// are carried out by ios/Runner/NoticeActions.swift.
//
// A title leaves the app only under the rule of the watch library (EXT-005):
// nothing is locked and nothing would ask for a PIN.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../platform/app_links.dart' show kLinkScheme;
import '../remote/watch_library.dart';
import '../services/app_services.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../twitch/live_notifications.dart' show liveNoticeId;
import '../widgets/format.dart' show episodeCode;
import 'in_app_notices.dart';
import 'notifier.dart';

/// Opens «Downloads».
const kDownloadsLink = '$kLinkScheme://downloads'; // l10n-ignore

/// The page of [itemId] in the library of [scope] (`WatchLibrary.privacy`):
/// a notice of another profile is taken back and its buttons do nothing.
String titleNoticePayload(String itemId, String scope) => Uri(
  scheme: kLinkScheme,
  host: 'item',
  pathSegments: [itemId],
  queryParameters: {'s': scope},
).toString();

/// The episode of [batch] the user waits for: the show has progress, and
/// «Continue» would play this one. Null: none.
ShowEpisode? awaitedEpisode(List<ShowEpisode> show, Set<String> batch) {
  if (!show.any((e) => e.progress != null)) return null;
  final next = showContinueTarget(show)?.episode;
  return next != null && batch.contains(next.item.id) ? next : null;
}

class TitleNotices {
  TitleNotices(this.services, {bool? supported, bool Function()? away})
    : supported = supported ?? (!kIsWeb && Platform.isIOS),
      _away = away ?? _notInFront;

  /// Shows of one batch that are told about.
  static const showLimit = 3;

  static bool _notInFront() =>
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;

  final AppServices services;
  final bool supported;
  final bool Function() _away;

  late final WatchLibrary _library = WatchLibrary(services);

  /// What is ready since the app was in front.
  final Set<String> _ready = {};

  /// Episodes told about.
  final Set<String> _told = {};
  bool _asked = false;

  bool get _wanted => supported && !services.onboardingPending && _away();

  AppLocalizations get _l => _library.l10n;

  bool get _quiet =>
      services.liveNotifications.quietHours.covers(services.clock().toLocal());

  /// The user looked: the next download starts a new count.
  void cameBack() => _ready.clear();

  void profileChanged() {
    _ready.clear();
    _told.clear();
  }

  /// [itemId] is on the iPhone. One notice for all of them: the next one
  /// takes its place.
  Future<void> downloaded(String itemId, String title) async {
    if (!_wanted) return;
    // Seen twice: as a finished job and as a copy.
    if (!_ready.add(itemId)) return;
    final n = _ready.length;
    if (n > 1) {
      return _show(
        TitleNotice(
          id: _downloadId,
          title: _l.noticeDownloadsOffline(n),
          body: _l.noticeDownloadOffline,
          payload: kDownloadsLink,
          quiet: _quiet,
        ),
      );
    }
    final scope = await _scope();
    LibraryItem? item;
    try {
      item = scope == null ? null : await services.library.item(itemId);
    } catch (e) {
      debugPrint('Title notices: not read: ${e.runtimeType}');
    }
    final startable = item == null ? null : await _startable(itemId);
    // A second download came meanwhile, or the user.
    if (_ready.length != 1 || !_ready.contains(itemId) || !_wanted) return;
    // A track has no buttons: there is nothing to watch.
    final track = item?.kind == ItemKind.track;
    if (scope == null || !_open || startable == null && !track) {
      return _show(
        TitleNotice(
          id: _downloadId,
          title: _l.noticeDownloadOffline,
          payload: kDownloadsLink,
          quiet: _quiet,
        ),
      );
    }
    await _show(
      TitleNotice(
        id: _downloadId,
        title: title,
        body: _l.noticeDownloadOffline,
        payload: titleNoticePayload(itemId, scope),
        buttons: track ? TitleButtons.none : _buttons,
        quiet: _quiet,
      ),
    );
  }

  /// [batch] is new in the library. Only what the user waits for is told:
  /// a folder with whole seasons must not fill the watch.
  Future<void> episodes(List<LibraryItem> batch) async {
    if (!_wanted || services.profileControl.restricted) return;
    final scope = await _scope();
    if (scope == null) return;
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    final fresh = [
      for (final i in batch)
        if (i.kind == ItemKind.episode && i.showId != null) i,
    ]..sort((a, b) => (b.addedAt ?? epoch).compareTo(a.addedAt ?? epoch));
    final ids = {for (final e in fresh) e.id};
    var told = 0;
    for (final showId in {for (final e in fresh) e.showId!}) {
      if (told == showLimit) return;
      try {
        final episodes = await _library.showEpisodes(showId);
        final next = awaitedEpisode(episodes.episodes, ids)?.item;
        if (next == null || _told.contains(next.id)) continue;
        final show = await services.library.item(showId);
        if (show == null || await _startable(next.id) == null) continue;
        // While it was read, a lock may have closed or the profile changed.
        if (!_wanted || await _scope() != scope) return;
        if (!_told.add(next.id)) continue;
        told++;
        final l = _l;
        await _show(
          TitleNotice(
            id: liveNoticeId('episode-$showId'),
            title: show.title,
            body: l.noticeNewEpisode('${episodeCode(l, next)} ${next.title}'),
            payload: titleNoticePayload(next.id, scope),
            buttons: _buttons,
            quiet: _quiet,
          ),
        );
      } catch (e) {
        debugPrint('Title notices: show not read: ${e.runtimeType}');
      }
    }
  }

  /// A download was put into the queue: with the app in front the user is
  /// asked, once, whether it may tell when it is ready.
  Future<void> askOnce() async {
    if (_asked || !supported || services.onboardingPending || _away()) return;
    _asked = true;
    await services.localNotifier.prepare(InAppNoticeKind.download);
  }

  static final int _downloadId = liveNoticeId('download');

  /// Titles may leave the app now.
  bool get _open =>
      _library.gate == null && services.profileControl.mayLeaveApp;

  /// Whose library it is; null: titles stay in the app.
  Future<String?> _scope() async {
    if (!_open) return null;
    final scope = (await _library.privacy())['scope'];
    return _open && scope is String ? scope : null;
  }

  Future<LibraryItem?> _startable(String id) async {
    try {
      return await _library.startable(id);
    } catch (e) {
      debugPrint('Title notices: not read: ${e.runtimeType}');
      return null;
    }
  }

  TitleButtons get _buttons =>
      services.sync.devices().any(
        (d) => !d.thisDevice && d.kind == SyncDeviceKind.tv,
      )
      ? TitleButtons.tvAndLater
      : TitleButtons.later;

  /// Only on this iPhone, never as a push to the other devices: the file is
  /// here.
  Future<void> _show(TitleNotice notice) => services.localNotifier.show(
    SystemNotice(
      kind: InAppNoticeKind.download,
      title: notice.title,
      body: notice.body,
      item: notice,
    ),
  );
}
