// SPDX-License-Identifier: MPL-2.0
//
// What the channel page shows (TWI-036) and how it is loaded. The base
// (channel, live stream, VODs, highlights, clips, schedule) comes from
// [TwitchService.channelPage] (TWI-013); the page then asks Helix for what
// only it needs: the followers' total, the best clips of the week for the
// «Главная» tab, and the «Записи» and «Клипы» lists for the chosen filter,
// sort and period. Each list is loaded once per choice and kept while the
// page is open. Signed out, everything comes from the library cache and
// the Helix-only parts stay empty.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../twitch/twitch_backend.dart';
import '../../../twitch/twitch_models.dart';
import '../../../twitch/twitch_service.dart';
import 'channel_links.dart';

/// The tabs of the channel page, in order.
enum TwitchChannelTab { home, videos, clips, schedule, categories, about }

/// The periods of the «Клипы» tab.
enum TwitchClipPeriod {
  day(Duration(hours: 24)),
  week(Duration(days: 7)),
  month(Duration(days: 30)),
  all(null);

  const TwitchClipPeriod(this.length);

  final Duration? length;

  /// The earliest creation time of the period; null: all time.
  DateTime? since(DateTime now) {
    final l = length;
    return l == null ? null : now.subtract(l);
  }
}

/// Categories of a channel `(game id, name, box art)`: live now, then the
/// chapters of its VODs, most played first (TWI-008 chapters).
List<TwitchCategory> channelCategories(
  TwitchStream? live,
  Iterable<TwitchVideo> videos,
) {
  final names = <String, String>{};
  final art = <String, String?>{};
  final time = <String, Duration>{};
  if (live case TwitchStream(:final gameId?, :final gameName?)) {
    names[gameId] = gameName;
    time[gameId] = const Duration(days: 365);
  }
  for (final v in videos) {
    for (final c in v.chapters) {
      final name = c.gameName;
      if (name == null || c.approximate && names.containsKey(c.gameId)) {
        continue;
      }
      names.putIfAbsent(c.gameId, () => name);
      art.putIfAbsent(c.gameId, () => c.boxArtUrl);
      final end = c.end ?? v.duration;
      final played = end > c.start ? end - c.start : Duration.zero;
      time[c.gameId] = (time[c.gameId] ?? Duration.zero) + played;
    }
  }
  final ids = names.keys.toList()
    ..sort(
      (a, b) => (time[b] ?? Duration.zero).compareTo(time[a] ?? Duration.zero),
    );
  return [
    for (final id in ids)
      TwitchCategory(id: id, name: names[id]!, boxArtUrl: art[id]),
  ];
}

/// The channel page's data. Listen to it: every load notifies.
class TwitchChannelData extends ChangeNotifier {
  TwitchChannelData({required this.twitch, required TwitchChannel channel})
    : _page = TwitchChannelPage(channel: channel);

  final TwitchService twitch;

  TwitchBackend get _backend => twitch.backend;

  TwitchChannelPage _page;
  TwitchChannelPage get page => _page;
  TwitchChannel get channel => _page.channel;
  TwitchStream? get live => _page.live;

  bool _loaded = false;

  /// The base page came (from Helix or the cache).
  bool get loaded => _loaded;

  /// From Helix; false: only the library cache.
  bool get online => _page.online;

  int? _followers;

  /// Followers' total (`channels/followers`); null: unknown.
  int? get followers => _followers;

  ChannelPanelsData? _panels;
  bool _bannerKnown = false;

  /// The picture over the page (DSN-047): the channel's banner, else the
  /// picture of its offline player, else what is on air.
  String? get bannerUrl =>
      _panels?.bannerUrl ?? channel.bannerUrl ?? live?.preview(1280, 720);

  /// There is none, for certain: the page closes the gap.
  bool get noBanner => _bannerKnown && bannerUrl == null;

  /// «Ссылки канала» (TWI-037): GQL panels in full builds with the flag,
  /// else the Helix description with its links.
  ChannelLinksData get links =>
      ChannelLinksData.of(_page.channel.description, _panels);

  List<TwitchClip>? _weekClips;

  /// The best clips of the last 7 days for «Главная»; null while loading.
  List<TwitchClip>? get weekClips => _weekClips;

  TwitchVideoType _videoType = TwitchVideoType.archive;
  TwitchVideoType get videoType => _videoType;

  TwitchVideoSort _videoSort = TwitchVideoSort.time;
  TwitchVideoSort get videoSort => _videoSort;

  String? _game;

  /// «Категории канала» chose a game: «Записи» shows only VODs with a
  /// chapter of it.
  String? get game => _game;

  final _videos = <(TwitchVideoType, TwitchVideoSort), List<TwitchVideo>>{};
  final _videosLoading = <(TwitchVideoType, TwitchVideoSort)>{};

  TwitchClipPeriod _clipPeriod = TwitchClipPeriod.week;
  TwitchClipPeriod get clipPeriod => _clipPeriod;

  final _clips = <TwitchClipPeriod, List<TwitchClip>>{};
  final _clipsLoading = <TwitchClipPeriod>{};

  bool _disposed = false;

  /// Loads the base page, then the followers and the week's clips.
  Future<void> load() async {
    final page = await twitch.channelPage(channel);
    if (_disposed) return;
    _page = page;
    _loaded = true;
    _videos[(TwitchVideoType.archive, TwitchVideoSort.time)] = page.vods;
    _videos[(TwitchVideoType.highlight, TwitchVideoSort.time)] =
        page.highlights;
    _notify();
    final id = page.channel.userId;
    // Panels need no Twitch sign-in; store builds never ask (GQL).
    unawaited(_loadPanels(id));
    if (!page.online || id == null) {
      _weekClips = const [];
      _notify();
      return;
    }
    await Future.wait([
      _guard(() async => _followers = await _backend.followersTotal(id)),
      _guard(() async {
        final week = await _backend.clips(
          id,
          limit: 12,
          since: TwitchClipPeriod.week.since(twitch.clock()),
        );
        _weekClips = week;
        _clips[TwitchClipPeriod.week] = week;
      }),
    ]);
    _weekClips ??= const [];
    _notify();
  }

  /// The VODs of the chosen type and order, filtered by [game]; null
  /// while loading.
  List<TwitchVideo>? get videos {
    final key = (_videoType, _videoSort);
    final list = _videos[key] ?? _cached(key);
    if (list == null) {
      unawaited(_loadVideos(key));
      return null;
    }
    final g = _game;
    if (g == null) return list;
    return [
      for (final v in list)
        if (v.chapters.any((c) => c.gameId == g)) v,
    ];
  }

  /// Signed out: the cache has VODs and highlights, newest first.
  List<TwitchVideo>? _cached((TwitchVideoType, TwitchVideoSort) key) {
    if (online || !_loaded) return null;
    final all = [
      ..._page.vods,
      ..._page.highlights,
    ].where((v) => v.type == key.$1).toList();
    if (key.$2 == TwitchVideoSort.views) {
      all.sort((a, b) => b.viewCount.compareTo(a.viewCount));
    }
    return all;
  }

  bool get videosLoading => _videosLoading.contains((_videoType, _videoSort));

  Future<void> _loadVideos((TwitchVideoType, TwitchVideoSort) key) async {
    final id = channel.userId;
    if (!_loaded || id == null || !_videosLoading.add(key)) return;
    try {
      await _guard(() async {
        _videos[key] = await _backend.videos(
          id,
          type: key.$1,
          sort: key.$2,
          limit: 40,
        );
      });
    } finally {
      _videosLoading.remove(key);
      _videos[key] ??= const [];
      _notify();
    }
  }

  void setVideoType(TwitchVideoType type) {
    if (type == _videoType) return;
    _videoType = type;
    _notify();
  }

  void setVideoSort(TwitchVideoSort sort) {
    if (sort == _videoSort) return;
    _videoSort = sort;
    _notify();
  }

  /// [gameId] null: all categories. A game shows past broadcasts, where
  /// the chapters are.
  void setGame(String? gameId) {
    _game = gameId;
    if (gameId != null) _videoType = TwitchVideoType.archive;
    _notify();
  }

  /// The clips of the chosen period; null while loading.
  List<TwitchClip>? get clips {
    final list = _clips[_clipPeriod];
    if (list == null) {
      if (!online && _loaded) return const [];
      unawaited(_loadClips(_clipPeriod));
    }
    return list;
  }

  Future<void> _loadClips(TwitchClipPeriod period) async {
    final id = channel.userId;
    if (!_loaded || id == null || !_clipsLoading.add(period)) return;
    try {
      await _guard(() async {
        _clips[period] = await _backend.clips(
          id,
          limit: 40,
          since: period.since(twitch.clock()),
        );
      });
    } finally {
      _clipsLoading.remove(period);
      _clips[period] ??= const [];
      _notify();
    }
  }

  void setClipPeriod(TwitchClipPeriod period) {
    if (period == _clipPeriod) return;
    _clipPeriod = period;
    _notify();
  }

  /// Categories of the channel (live game, then VOD chapters).
  List<TwitchCategory> get categories =>
      channelCategories(live, [..._page.vods, ..._page.highlights]);

  /// The newest past broadcast, for «Последний эфир» on «Главная».
  TwitchVideo? get lastBroadcast => _page.vods.firstOrNull;

  /// The nearest scheduled broadcast.
  TwitchScheduleSegment? get nextSegment => _page.schedule.firstOrNull;

  Future<void> _loadPanels(String? id) async {
    final panels = await loadChannelPanels(id);
    if (_disposed) return;
    _panels = panels ?? _panels;
    _bannerKnown = true;
    _notify();
  }

  Future<void> _guard(Future<void> Function() call) async {
    try {
      await call();
    } on TwitchUnavailable catch (e) {
      debugPrint('Twitch channel ${channel.login}: $e');
    } catch (e) {
      debugPrint('Twitch channel ${channel.login}: $e');
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
