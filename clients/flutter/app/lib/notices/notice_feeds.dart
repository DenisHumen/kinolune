// SPDX-License-Identifier: MPL-2.0
//
// Where in-app notices come from (UI-026, ADR-0090). Only events the app
// already has, no requests of its own: the library's "recently added"
// queries (they re-run when the library changes, so a scan by hand or by
// the watcher shows up), the takeovers of pa-sync (another device of the
// profile started a title), the offline download queue, the Twitch VOD and
// recording queues of the core (read every 30 s, local calls), the "X is
// live" alerts of TWI-009, a source or server down for a while (UI-053,
// availability_notices.dart). New app releases have their own strip
// (PKG-022).
//
// Nothing is announced for what was already there when the app started.
// A profile switch drops the queue and starts over. Library notices are
// not shown to a restricted (kid) profile; protected and personal
// libraries (UI-025) plug their rule into [InAppNotices.filter].

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../files/library_upload.dart' show openDownloadsScreen;
import '../offline/offline_downloads.dart';
import '../screens/drive_disc.dart' show DriveDiscNotices;
import '../screens/playback.dart';
import '../screens/routes.dart';
import '../screens/twitch/twitch_archive_screens.dart';
import '../screens/twitch/twitch_downloads_screen.dart';
import '../screens/twitch/twitch_play.dart';
import '../services/app_services.dart';
import '../sources/source_text.dart' show formatAgo;
import '../sync/device_sync.dart';
import '../twitch/live_notifications.dart' show LiveAlertInfo;
import '../twitch/twitch_archive.dart' show TwitchRecordingItem;
import '../twitch/twitch_downloads.dart';
import '../twitch/twitch_service.dart';
import '../widgets/artwork.dart' show kDemoArtScheme;
import '../widgets/artwork_image.dart' show artworkProvider;
import '../widgets/format.dart';
import '../widgets/local_pictures.dart';
import 'availability_notices.dart';
import 'in_app_notices.dart';
import 'new_media_banner.dart' show maxNoticeMedia, noticeMediaPage;
import 'notifier.dart';
import 'remote_default_notice.dart';
import 'server_system_notices.dart';
import 'title_notices.dart';

/// How often the Twitch download and recording queues are read.
const twitchQueuePoll = Duration(seconds: 30);

/// How many of the newest movies and episodes are compared.
const _recentWindow = 40;

/// Turns the events of [services] into notifications, all delivered
/// through [AppServices.notifier] (SUB-005).
/// BUG-114: [item] re-read through [reread] every [step] until it has a
/// backdrop or poster, at most for [wait] (or until [stop]); the last read
/// either way.
@visibleForTesting
Future<LibraryItem> waitForArt(
  LibraryItem item,
  Future<LibraryItem?> Function(String id) reread, {
  required Duration wait,
  Duration step = const Duration(milliseconds: 400),
  bool Function()? stop,
}) async {
  bool hasArt(LibraryItem i) =>
      (i.backdropUrl ?? i.posterUrl)?.isNotEmpty ?? false;
  final deadline = DateTime.now().add(wait);
  var current = item;
  await findPosters([if (item.backdropUrl == null) item], atMost: wait);
  while (!hasArt(current) && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(step);
    if (stop?.call() ?? false) break;
    try {
      current = await reread(current.id) ?? current;
    } catch (_) {}
  }
  return current;
}

class NoticeFeeds {
  NoticeFeeds(this.services, {TitleNotices? titles})
    : _titles = titles ?? TitleNotices(services);

  final AppServices services;

  /// EXT-003: the same news as a system notification, while the app is away.
  final TitleNotices _titles;
  AppLifecycleListener? _lifecycle;

  InAppNotices get notices => services.notices;

  Notifier get _notifier => services.notifier;

  bool _started = false;
  bool _disposed = false;
  final List<StreamSubscription<Object?>> _subs = [];
  final List<VoidCallback> _unlisten = [];
  Timer? _poll;
  int? _profileId;
  AvailabilityNotices? _availability;
  RemoteDefaults? _remote;
  ServerSystemNotices? _system;
  DriveDiscNotices? _discs;

  /// Follows the events once [services] has all of its services (UI-076):
  /// that is before sync starts, so none of its events is missed.
  void start() {
    if (_started || _disposed) return;
    if (!services.loaded || !services.joined) {
      services.addListener(_waitLoaded);
      return;
    }
    _started = true;
    _lifecycle = AppLifecycleListener(onResume: _titles.cameBack);
    _profileId = services.profileControl.active?.id;
    _listen(services.profileControl, _onProfile);
    _followLibrary();
    if (services.personal case final p?) {
      _subs.add(p.changes.listen((_) => unawaited(_dropHidden())));
    }
    _followRepairs();
    unawaited(services.achievements.start());
    _subs.add(services.sync.events.listen(_onSync, onError: (_) {}));
    if (services.offline case final off?) _listen(off, _onOffline, seed: true);
    _listen(services.liveNotifications, _onLive, seed: true);
    _availability = AvailabilityNotices(
      availability: services.availability,
      post: _post,
    )..start();
    // SRV-029: access away from home follows the default, and is said once.
    _remote = RemoteDefaults(services, post: _post)..start();
    // DIST-073: a disk of Kinolune OS fails, a copy was not made.
    _system = ServerSystemNotices(services, post: _post)..start();
    _discs = DriveDiscNotices(services, post: _post)..start();
    if (services.twitchDownloads != null || services.twitchArchive != null) {
      unawaited(_pollTwitch());
      _poll = Timer.periodic(twitchQueuePoll, (_) => unawaited(_pollTwitch()));
    }
  }

  /// BUG-199: a card of new titles goes when one of them is not in the
  /// library any more: it moved to «Personal», maybe behind a password.
  Future<void> _dropHidden() async {
    final cards = [
      ?services.notices.current,
      ...services.notices.queued,
    ].where((n) => n.kind == InAppNoticeKind.library);
    for (final n in cards) {
      final ids = {
        ?n.itemId,
        for (final m in n.media) ...[
          m.item.id,
          for (final e in m.episodes) e.id,
        ],
      };
      for (final id in ids) {
        if (await services.library.item(id) == null) {
          services.notices.remove(n.id);
          break;
        }
      }
    }
  }

  void _waitLoaded() {
    if (!services.loaded || !services.joined) return;
    services.removeListener(_waitLoaded);
    start();
  }

  void dispose() {
    _disposed = true;
    services.achievements.stop();
    services.removeListener(_waitLoaded);
    _poll?.cancel();
    _availability?.dispose();
    _remote?.dispose();
    _system?.dispose();
    _discs?.dispose();
    _lifecycle?.dispose();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    for (final u in _unlisten) {
      u();
    }
  }

  void _listen(Listenable l, VoidCallback f, {bool seed = false}) {
    l.addListener(f);
    _unlisten.add(() => l.removeListener(f));
    if (seed) f();
  }

  bool get _restricted => services.profileControl.restricted;

  void _post(InAppNotice n) {
    if (_disposed || services.onboardingPending) return;
    _notifier.post(n);
  }

  // -------------------------------------------------------------- profile

  void _onProfile() {
    final id = services.profileControl.active?.id;
    if (id == _profileId) return;
    _profileId = id;
    notices.clear();
    // What the new profile sees is its starting point.
    _seen.clear();
    _since = null;
    _batchId = null;
    _batchWaits = false;
    services.achievements.profileChanged();
    _titles.profileChanged();
    // PLAY-020: everybody has his own place on a disc.
    unawaited(services.driveDiscs.placesChanged());
  }

  // --------------------------------------------------------------- repair

  /// LIB-030: the damaged library file mended itself, on start or while the
  /// app runs. Said once, with what the user may miss; on start the folders
  /// are read again here (a repair of the open library does it itself).
  void _followRepairs() {
    final library = services.library;
    if (library is! LibraryRepairs) return;
    final repairs = library as LibraryRepairs;
    _subs.add(repairs.repairs.listen((_) => _tellRepair(repairs)));
    if (_tellRepair(repairs)) unawaited(services.scan());
  }

  bool _tellRepair(LibraryRepairs repairs) {
    final done = repairs.takeRepair();
    if (done == null) return false;
    final from = done.restoredFrom;
    _post(
      InAppNotice(
        id: 'library-repair',
        kind: InAppNoticeKind.repair,
        title: (l) => l.libraryRepairedTitle,
        body: (l) => from != null
            ? l.libraryRepairedFromCopy(
                formatAgo(l, from, now: services.clock()),
              )
            : done.userDataLost
            ? l.libraryRepairedWithLoss
            : l.libraryRepairedWhole,
        duration: const Duration(seconds: 20),
      ),
    );
    return true;
  }

  // -------------------------------------------------------------- library

  final Map<ItemKind, Set<String>> _seen = {};
  DateTime? _since;
  String? _batchId;
  final List<LibraryItem> _batch = [];
  int _batchSeq = 0;

  /// The batch is on its way: its banner still waits for artwork.
  bool _batchWaits = false;
  DateTime _artUntil = DateTime(0);
  final Map<String, LibraryItem?> _shows = {};

  /// What [_enrich] read for the titles of the current batch, by item id:
  /// a batch posted again (it grew) keeps its ratings and counts until
  /// they are read again.
  final Map<String, NoticeMedia> _rich = {};

  void _followLibrary() {
    for (final kind in const [ItemKind.movie, ItemKind.episode]) {
      _subs.add(
        services.library
            .recentlyAdded(kind: kind, limit: _recentWindow)
            .listen((items) => _onRecent(kind, items), onError: (_) {}),
      );
    }
  }

  void _onRecent(ItemKind kind, List<LibraryItem> items) {
    final seen = _seen[kind];
    final fresh = seen == null
        ? const <LibraryItem>[]
        : [
            for (final i in items)
              if (!seen.contains(i.id) &&
                  _isNew(i) &&
                  !services.cameWithSource(i.addedAt))
                i,
          ];
    (_seen[kind] ??= {}).addAll(items.map((i) => i.id));
    for (final i in items) {
      final at = i.addedAt;
      if (at != null && (_since == null || at.isAfter(_since!))) _since = at;
    }
    if (_restricted) return;
    final id = _batchId;
    final open = id != null && (_batchWaits || notices.contains(id));
    final renamed = open && _reread(items);
    if (fresh.isEmpty) {
      if (open) unawaited(_refresh(id, changed: renamed));
      return;
    }
    if (kind == ItemKind.episode) unawaited(_titles.episodes(fresh));
    if (!open) {
      _batchId = 'library-${++_batchSeq}';
      _batchWaits = true;
      _artUntil = DateTime.now().add(artWait);
      _batch.clear();
      _rich.clear();
    }
    _batch.addAll(fresh);
    unawaited(_postBatch(_batchId!, List.of(_batch)));
  }

  /// BUG-319: a scan finds a title by its file name; its translated name,
  /// artwork and description come a moment later, for each title in its own
  /// time. Puts what [items] say now into the batch; whether it changed.
  bool _reread(List<LibraryItem> items) {
    final now = {for (final i in items) i.id: i};
    var changed = false;
    for (var i = 0; i < _batch.length; i++) {
      final item = now[_batch[i].id];
      if (item == null || _looksSame(_batch[i], item)) continue;
      _batch[i] = item;
      changed = true;
    }
    return changed;
  }

  /// Shows the banner [id] again when a title of it ([changed]) or a show
  /// of its episodes got its metadata.
  Future<void> _refresh(String id, {required bool changed}) async {
    final showIds = {for (final i in _batch) ?i.showId};
    for (final showId in showIds) {
      final before = _shows[showId];
      if (before == null) continue;
      LibraryItem? show;
      try {
        show = await services.library.item(showId);
      } catch (_) {}
      if (show == null || _looksSame(before, show)) continue;
      _shows[showId] = show;
      changed = true;
    }
    if (!changed || _disposed || id != _batchId) return;
    if (!_batchWaits && !notices.contains(id)) return;
    await _postBatch(id, List.of(_batch));
  }

  static bool _looksSame(LibraryItem a, LibraryItem b) =>
      a.title == b.title &&
      a.year == b.year &&
      a.overview == b.overview &&
      a.posterUrl == b.posterUrl &&
      a.backdropUrl == b.backdropUrl;

  /// Not in the window before, and added after the newest item then (an
  /// older item can slide into the window when a newer one is removed).
  bool _isNew(LibraryItem i) {
    final at = i.addedAt;
    final since = _since;
    return at == null || since == null || at.isAfter(since);
  }

  Future<LibraryItem?> _show(String? id) async {
    if (id == null) return null;
    if (_shows.containsKey(id)) return _shows[id];
    LibraryItem? show;
    try {
      show = await services.library.item(id);
    } catch (_) {}
    return _shows[id] = show;
  }

  int _postSeq = 0;

  /// BUG-114: how long a «new in the library» banner waits for the
  /// artwork of its first title (the metadata comes a moment after the
  /// scan) before it shows anyway.
  static Duration artWait = const Duration(seconds: 5);

  /// [batch] with its first title re-read until it has artwork (or
  /// [artWait] passes), the artwork then loaded into the cache: the banner
  /// opens with its picture instead of the placeholder (BUG-114).
  Future<List<LibraryItem>> _withArt(List<LibraryItem> batch) async {
    if (batch.isEmpty) return batch;
    // One wait for the whole batch, however often it grows or changes.
    final deadline = _artUntil;
    final first = await waitForArt(
      batch.first,
      (id) => services.library.item(id),
      wait: deadline.difference(DateTime.now()),
      stop: () => _disposed,
    );
    if (_disposed) return batch;
    final url = first.backdropUrl ?? first.posterUrl;
    if (url != null && url.isNotEmpty && !url.startsWith(kDemoArtScheme)) {
      final left = deadline.difference(DateTime.now());
      if (left > Duration.zero) await _precache(url, left);
    }
    return [first, ...batch.skip(1)];
  }

  Future<void> _precache(String url, Duration timeout) async {
    final done = Completer<void>();
    final stream = artworkProvider(
      url,
      width: 1280,
    ).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (_, _) {
        if (!done.isCompleted) done.complete();
      },
      onError: (_, _) {
        if (!done.isCompleted) done.complete();
      },
    );
    stream.addListener(listener);
    await done.future.timeout(timeout, onTimeout: () {});
    stream.removeListener(listener);
  }

  Future<void> _postBatch(String id, List<LibraryItem> batch) async {
    final seq = ++_postSeq;
    batch = await _withArt(batch);
    if (_disposed || id != _batchId || seq != _postSeq) return;
    final movies = [
      for (final i in batch)
        if (i.kind == ItemKind.movie) i,
    ];
    final episodes = [
      for (final i in batch)
        if (i.kind == ItemKind.episode) i,
    ];
    final showIds = {for (final e in episodes) e.showId};
    final shows = <String?, LibraryItem?>{
      for (final s in showIds) s: await _show(s),
    };
    if (_disposed || id != _batchId || seq != _postSeq) return;
    String showName(LibraryItem e) => shows[e.showId]?.title ?? e.title;
    final media = [
      for (final m in _media(movies, episodes, shows))
        switch (_rich[m.item.id]) {
          null => m,
          final r => m.copyWith(
            ratings: r.ratings,
            seasonCount: r.seasonCount,
            episodeCount: r.episodeCount,
          ),
        },
    ];
    NoticeAction? openFirst;
    if (media.isNotEmpty) openFirst = media.first.onOpen;
    final duration = _durationFor(media.length);
    InAppNotice build(List<NoticeMedia> media) {
      if (episodes.isEmpty && movies.length == 1) {
        final m = movies.single;
        return InAppNotice(
          id: id,
          kind: InAppNoticeKind.library,
          itemId: m.id,
          title: (_) => m.year == null ? m.title : '${m.title} (${m.year})',
          body: (l) => l.noticeNewMovie,
          onAction: (ctx) => openItem(ctx, m),
          duration: duration,
          media: media,
        );
      }
      if (movies.isEmpty && showIds.length == 1) {
        final show = shows[episodes.first.showId];
        final e = episodes.first;
        return InAppNotice(
          id: id,
          kind: InAppNoticeKind.library,
          itemId: episodes.length == 1 ? e.id : show?.id,
          title: (_) => showName(e),
          body: (l) => episodes.length == 1
              ? l.noticeNewEpisode('${episodeCode(l, e)} ${e.title}')
              : l.noticeNewEpisodes(episodes.length),
          onAction: openFirst,
          duration: duration,
          media: media,
        );
      }
      final names = <String>{
        for (final i in batch)
          i.kind == ItemKind.episode ? showName(i) : i.title,
      }.toList();
      return InAppNotice(
        id: id,
        kind: InAppNoticeKind.library,
        title: (l) => l.noticeNewInLibrary,
        body: (l) => names.length > 3
            ? l.noticeNamesMore(names.take(3).join(', '), names.length - 3)
            : names.join(', '),
        onAction: openFirst,
        duration: duration,
        media: media,
      );
    }

    // Closed by the user meanwhile.
    if (!_batchWaits && !notices.contains(id)) return;
    _batchWaits = false;
    _post(build(media));
    // DSN-032: then the ratings and the seasons and episodes of the shows.
    final rich = await _enrich(media);
    if (_disposed || id != _batchId || seq != _postSeq) return;
    if (!notices.contains(id)) return;
    for (final m in rich) {
      _rich[m.item.id] = m;
    }
    _post(build(rich));
  }

  /// The pages of a «new in the library» banner (DSN-032): one per movie
  /// and one per show, the newest first.
  List<NoticeMedia> _media(
    List<LibraryItem> movies,
    List<LibraryItem> episodes,
    Map<String?, LibraryItem?> shows,
  ) {
    final byShow = <String?, List<LibraryItem>>{};
    for (final e in episodes) {
      (byShow[e.showId] ??= []).add(e);
    }
    final pages = <(DateTime?, NoticeMedia)>[
      for (final m in movies)
        (m.addedAt, NoticeMedia(item: m, onOpen: (ctx) => openItem(ctx, m))),
      for (final MapEntry(key: showId, value: eps) in byShow.entries)
        (
          _newest(eps),
          NoticeMedia(
            item: shows[showId] ?? eps.first,
            episodes: eps,
            onOpen: switch (shows[showId]) {
              null => null,
              final show when eps.length == 1 => (ctx) => openItem(
                ctx,
                eps.single,
                show: show,
              ),
              final show => (ctx) => openItem(ctx, show),
            },
          ),
        ),
    ];
    final epoch = DateTime.fromMillisecondsSinceEpoch(0);
    pages.sort((a, b) => (b.$1 ?? epoch).compareTo(a.$1 ?? epoch));
    return [for (final (_, m) in pages.take(maxNoticeMedia)) m];
  }

  static DateTime? _newest(List<LibraryItem> items) {
    DateTime? out;
    for (final i in items) {
      final at = i.addedAt;
      if (at != null && (out == null || at.isAfter(out))) out = at;
    }
    return out;
  }

  /// Longer for a banner with several titles: a few seconds per page.
  static Duration _durationFor(int pages) {
    if (pages < 2) return InAppNotice.defaultDuration;
    final d = InAppNotice.defaultDuration + noticeMediaPage * (pages - 1);
    return d > _maxDuration ? _maxDuration : d;
  }

  static const _maxDuration = Duration(seconds: 30);

  /// Ratings of every title and the number of seasons and episodes of the
  /// shows; what cannot be read stays out.
  Future<List<NoticeMedia>> _enrich(List<NoticeMedia> media) async {
    final library = services.library;
    return Future.wait([
      for (final m in media)
        () async {
          var out = m;
          if (library case final LibraryDetails d
              when m.item.kind != ItemKind.episode) {
            try {
              final details = await d
                  .details(m.item.id)
                  .timeout(const Duration(seconds: 5));
              out = out.copyWith(ratings: details.ratings);
            } catch (_) {}
          }
          if (m.item.kind == ItemKind.show) {
            try {
              final eps = await library
                  .episodes(m.item.id)
                  .first
                  .timeout(const Duration(seconds: 5));
              // Specials (season 0) are not a season of their own.
              final seasons = {
                for (final e in eps)
                  if ((e.season ?? 0) > 0) e.season,
              };
              out = out.copyWith(
                seasonCount: seasons.isEmpty ? null : seasons.length,
                episodeCount: eps.isEmpty ? null : eps.length,
              );
            } catch (_) {}
          }
          return out;
        }(),
    ]);
  }

  // -------------------------------------------------------------- handoff

  /// Another device of the profile started a title (`pb.takeover`); the
  /// title playing here has its own toast in the player (SYNC-003).
  void _onSync(SyncEvent e) {
    final itemId = e.itemId;
    final device = e.deviceId;
    if (e.kind != SyncEventKind.takeover || itemId == null || device == null) {
      return;
    }
    if (itemId == services.handoff.playingItemId) return;
    unawaited(_postHandoff(device, e.name, itemId));
  }

  Future<void> _postHandoff(
    String deviceId,
    String? name,
    String itemId,
  ) async {
    LibraryItem? item;
    try {
      item = await services.library.item(itemId);
    } catch (_) {}
    if (item == null || _disposed) return;
    final it = item;
    // Where the film is there, when that device has told it already.
    int? at;
    try {
      at = (await services.sync.playingElsewhere())
          .where((p) => p.deviceId == deviceId && p.itemId == itemId)
          .firstOrNull
          ?.positionMs;
    } catch (_) {}
    if (_disposed) return;
    String? device = name;
    if (device == null) {
      for (final d in services.sync.devices()) {
        if (d.id == deviceId) device = d.name;
      }
    }
    _post(
      InAppNotice(
        id: 'handoff-$deviceId-$itemId',
        kind: InAppNoticeKind.handoff,
        itemId: it.id,
        title: (l) => it.kind == ItemKind.episode
            ? '${episodeCode(l, it)} ${it.title}'
            : it.title,
        // The film first, then where it plays and how far it is.
        body: (l) {
          final there = device ?? l.devicesHandoffAnotherDevice;
          return at == null || at <= 0
              ? l.noticeHandoffBody(there)
              : '$there · ${formatClock(at)}';
        },
        actionLabel: (l) => l.noticeResumeHere,
        onAction: (ctx) => playVideo(ctx, it),
      ),
    );
  }

  // ------------------------------------------------------------ downloads

  final Map<String, OfflineState> _offline = {};
  bool _offlineSeeded = false;

  void _onOffline() {
    final off = services.offline;
    if (off == null) return;
    for (final d in off.downloads) {
      final key = d.jobId != null
          ? 'j${d.jobId}'
          : d.copyId != null
          ? 'c${d.copyId}'
          : 'i${d.itemId}';
      final prev = _offline[key];
      _offline[key] = d.state;
      if (_offlineSeeded && prev == null && d.state.isActive) {
        unawaited(_titles.askOnce());
      }
      final finished =
          d.state == OfflineState.done && (prev == null || prev.isActive);
      if (_offlineSeeded &&
          finished &&
          prev != OfflineState.done &&
          off.isVisible(d)) {
        _downloaded(d);
        unawaited(_titles.downloaded(d.itemId, d.title));
      }
    }
    _offlineSeeded = true;
  }

  static const _downloadsNotice = 'offline-downloads';

  /// Items on the card that is up or waits: one download is seen twice, as
  /// a finished job and as a copy.
  final Set<String> _ready = {};

  /// One card for a season or an album, not one per episode (BUG-192).
  void _downloaded(OfflineDownload d) {
    if (!services.notices.contains(_downloadsNotice)) _ready.clear();
    final itemId = d.itemId;
    _ready.add(itemId);
    final n = _ready.length;
    // `t7` is a track: nothing to watch.
    final watch = n == 1 && !itemId.startsWith('t');
    _post(
      InAppNotice(
        id: _downloadsNotice,
        kind: InAppNoticeKind.download,
        itemId: itemId,
        title: (l) => n == 1 ? d.title : l.noticeDownloadsOffline(n),
        body: (l) => l.noticeDownloadOffline,
        actionLabel: (l) => watch ? l.noticePlay : l.offlineScreenTitle,
        onAction: (ctx) async {
          if (!watch) return openDownloadsScreen(ctx);
          final item = await services.library.item(itemId);
          if (item != null && ctx.mounted) await playVideo(ctx, item);
        },
      ),
    );
  }

  final Map<String, TwitchDownloadState> _twitch = {};
  bool _twitchSeeded = false;

  bool _finished(TwitchDownloadState? prev, TwitchDownloadState now) =>
      now == TwitchDownloadState.done &&
      prev != TwitchDownloadState.done &&
      (prev == null || prev.isActive || prev == TwitchDownloadState.paused);

  Future<void> _pollTwitch() async {
    final hidden = services.profileControl.twitchHidden;
    final downloads = services.twitchDownloads;
    if (downloads != null) {
      try {
        for (final d in await downloads.list()) {
          final key = 'v${d.jobId}';
          final prev = _twitch[key];
          _twitch[key] = d.state;
          if (_twitchSeeded && !hidden && _finished(prev, d.state)) {
            final name = d.partLabel ?? d.file;
            _post(
              InAppNotice(
                id: 'twitch-$key',
                kind: InAppNoticeKind.download,
                title: (l) => name ?? l.noticeTwitchVideo,
                body: (l) => l.noticeDownloadTwitch,
                onAction: (ctx) => Navigator.of(ctx).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const TwitchDownloadsScreen(),
                  ),
                ),
              ),
            );
          }
        }
      } catch (_) {}
    }
    final archive = services.twitchArchive;
    if (archive != null) {
      try {
        for (final r in await archive.recordings()) {
          final key = 'r${r.jobId}';
          final prev = _twitch[key];
          _twitch[key] = r.state;
          // Recordings are never shown where the archive is hidden.
          if (_twitchSeeded &&
              services.visibleArchive != null &&
              _finished(prev, r.state)) {
            final login = r.login ?? r.userId;
            final channel = services.twitch.channelOf(login).displayName;
            final full = r.diskFull;
            _post(
              InAppNotice(
                id: 'twitch-$key',
                kind: InAppNoticeKind.download,
                title: (l) => full
                    ? l.twitchRecordDiskFullTitle(channel)
                    : l.twitchRecordReadyTitle(channel),
                body: (l) =>
                    full ? l.twitchRecordDiskFullBody : l.twitchRecordReadyBody,
                onAction: openTwitchArchive,
              ),
            );
            _notifyRecording(r, login, channel);
          }
        }
      } catch (_) {}
    }
    _twitchSeeded = true;
  }

  /// TWI-035: «Запись эфира <канал> готова» as a system notification too,
  /// so it reaches the user away from the app; a tap opens the channel.
  void _notifyRecording(TwitchRecordingItem r, String login, String channel) {
    if (_disposed || services.onboardingPending) return;
    final l = lookupAppLocalizations(
      services.locale.value ?? services.systemLocale(),
    );
    final now = DateTime.now();
    final alert = LiveAlertInfo(
      userId: r.userId,
      login: login,
      displayName: channel,
      // Its own notification id, apart from the broadcast's "is live".
      streamId: 'recording-${r.jobId}',
      startedAt: r.createdAt ?? now,
      detectedAt: now,
      source: 'recording',
    );
    unawaited(
      _notifier.show(
        SystemNotice(
          kind: InAppNoticeKind.download,
          target: alert,
          title: r.diskFull
              ? l.twitchRecordDiskFullTitle(channel)
              : l.twitchRecordReadyTitle(channel),
          body: r.diskFull
              ? l.twitchRecordDiskFullBody
              : l.twitchRecordReadyBody,
        ),
      ),
    );
  }

  // ----------------------------------------------------------------- live

  int _liveCount = 0;
  bool _liveSeeded = false;

  void _onLive() {
    final shown = services.liveNotifications.shown;
    if (_liveSeeded && shown.length > _liveCount) {
      for (final a in shown.skip(_liveCount)) {
        final extra = [?a.title, ?a.gameName].where((s) => s.isNotEmpty);
        _post(
          InAppNotice(
            id: 'live-${a.userId}-${a.streamId}',
            kind: InAppNoticeKind.live,
            title: (l) => l.twitchLiveNotificationTitle(a.displayName),
            body: extra.isEmpty ? null : (_) => extra.join(' · '),
            actionLabel: (l) => l.noticeWatch,
            onAction: (ctx) => playTwitch(ctx, TwitchPlayTarget.live(a.login)),
          ),
        );
      }
    }
    _liveCount = shown.length;
    _liveSeeded = true;
  }
}
