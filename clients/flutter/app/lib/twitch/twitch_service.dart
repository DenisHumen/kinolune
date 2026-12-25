// SPDX-License-Identifier: MPL-2.0
//
// The "Streams" section (Twitch, TWI-013) above a [TwitchBackend]:
// favourites kept on this device without a Twitch login (DEC-006, ADR-0011
// §5), their order and filters, the rows of the section's Home (research 06
// §6.2), the channel page (§6.3), search, the Continue hook of the app's
// Home (UI-007) and Device Code Flow sign-in.
//
// Without a login Helix is out of reach (it needs a token, and the project
// has no client id yet): favourites added by channel name are kept by
// login and resolved to a Twitch user id when Helix becomes available.
// Live status, new VODs and schedules then come from Helix; before that
// the section shows what the library cache has.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart' show Progress;
import '../screens/home_feed.dart' show ContinueEntry, ContinueKind;
import '../services/preferences.dart';
import '../start/late_twitch_backend.dart';
import 'twitch_backend.dart';
import 'twitch_clip_native.dart' show TwitchClipSource;
import 'twitch_models.dart';

/// Order of the favourites (pinned ones always first).
enum TwitchFavoriteSort { liveFirst, viewers, name, recentlyAdded, lastLive }

/// Which favourites to show.
enum TwitchFavoriteFilter { all, live, offline }

/// A favourite with what is known about it now.
class TwitchFavoriteEntry {
  const TwitchFavoriteEntry({
    required this.favorite,
    required this.channel,
    this.live,
  });

  final TwitchFavorite favorite;
  final TwitchChannel channel;

  /// The live stream; null when offline or unknown (no login).
  final TwitchStream? live;

  bool get isLive => live != null;
}

/// [entries] filtered and sorted; pinned favourites first in every order.
List<TwitchFavoriteEntry> sortFavorites(
  Iterable<TwitchFavoriteEntry> entries,
  TwitchFavoriteSort sort, [
  TwitchFavoriteFilter filter = TwitchFavoriteFilter.all,
]) {
  final list = [
    for (final e in entries)
      if (switch (filter) {
        TwitchFavoriteFilter.all => true,
        TwitchFavoriteFilter.live => e.isLive,
        TwitchFavoriteFilter.offline => !e.isLive,
      })
        e,
  ];
  int byName(TwitchFavoriteEntry a, TwitchFavoriteEntry b) => a
      .channel
      .displayName
      .toLowerCase()
      .compareTo(b.channel.displayName.toLowerCase());
  int byLive(TwitchFavoriteEntry a, TwitchFavoriteEntry b) =>
      (b.isLive ? 1 : 0) - (a.isLive ? 1 : 0);
  int byViewers(TwitchFavoriteEntry a, TwitchFavoriteEntry b) =>
      (b.live?.viewers ?? -1).compareTo(a.live?.viewers ?? -1);
  int byLastLive(TwitchFavoriteEntry a, TwitchFavoriteEntry b) {
    // Live now counts as "last live: now".
    final x = a.isLive ? DateTime(9999) : a.channel.lastLiveAt;
    final y = b.isLive ? DateTime(9999) : b.channel.lastLiveAt;
    if (x == null && y == null) return 0;
    if (x == null) return 1;
    if (y == null) return -1;
    return y.compareTo(x);
  }

  list.sort((a, b) {
    final pin = (b.favorite.pinned ? 1 : 0) - (a.favorite.pinned ? 1 : 0);
    if (pin != 0) return pin;
    final c = switch (sort) {
      TwitchFavoriteSort.liveFirst => _chain([byLive(a, b), byViewers(a, b)]),
      TwitchFavoriteSort.viewers => byViewers(a, b),
      TwitchFavoriteSort.name => 0,
      TwitchFavoriteSort.recentlyAdded => b.favorite.addedAt.compareTo(
        a.favorite.addedAt,
      ),
      TwitchFavoriteSort.lastLive => byLastLive(a, b),
    };
    return c != 0 ? c : byName(a, b);
  });
  return list;
}

int _chain(List<int> c) => c.firstWhere((x) => x != 0, orElse: () => 0);

/// A category on the section's Home: from live streams and VOD chapters.
class TwitchCategoryEntry {
  const TwitchCategoryEntry({required this.category, required this.count});

  final TwitchCategory category;

  /// Streams and VODs of the favourites in it.
  final int count;
}

/// A scheduled broadcast of a channel.
class TwitchUpcoming {
  const TwitchUpcoming({required this.channel, required this.segment});

  final TwitchChannel channel;
  final TwitchScheduleSegment segment;
}

/// Rows of the section's Home (research 06 §6.2).
class TwitchHome {
  const TwitchHome({
    required this.favorites,
    this.live = const [],
    this.continueVods = const [],
    this.newVods = const [],
    this.soon = const [],
    this.categories = const [],
    this.liveKnown = false,
  });

  final List<TwitchFavoriteEntry> favorites;

  /// Live now: favourites and follows, pinned first, then by viewers.
  final List<TwitchStream> live;
  final List<TwitchVideo> continueVods;

  /// New VODs of the favourites, newest first.
  final List<TwitchVideo> newVods;
  final List<TwitchUpcoming> soon;
  final List<TwitchCategoryEntry> categories;

  /// Live status comes from Helix: false without a login.
  final bool liveKnown;
}

/// The channel page (research 06 §6.3).
class TwitchChannelPage {
  const TwitchChannelPage({
    required this.channel,
    this.live,
    this.vods = const [],
    this.highlights = const [],
    this.clips = const [],
    this.schedule = const [],
    this.online = false,
  });

  final TwitchChannel channel;
  final TwitchStream? live;
  final List<TwitchVideo> vods;
  final List<TwitchVideo> highlights;
  final List<TwitchClip> clips;
  final List<TwitchScheduleSegment> schedule;

  /// From Helix; false: only the library cache.
  final bool online;
}

class TwitchSearchResults {
  const TwitchSearchResults({
    this.channels = const [],
    this.categories = const [],
    this.addByName,
    this.online = false,
  });

  final List<TwitchChannel> channels;
  final List<TwitchCategory> categories;

  /// The query is a valid channel name not among [channels]: offer
  /// "Add channel `name`" (works without a login).
  final String? addByName;
  final bool online;
}

/// What plays a Twitch stream or VOD: [TwitchService.playRoute].
enum TwitchPlayRoute {
  /// Our player through GQL/usher (full builds, signed config, TWI-004).
  native,

  /// The official embedded player (store builds, flag off; TWI-005).
  embed,

  /// The Twitch app or site (no player available).
  openOnTwitch,
}

/// What to play.
class TwitchPlayTarget {
  const TwitchPlayTarget.live(this.login)
    : videoId = null,
      startAt = null,
      title = null,
      exact = false,
      chapters = const [];
  const TwitchPlayTarget.vod(
    String this.videoId, {
    this.login,
    this.startAt,
    this.title,
    this.chapters = const [],
    this.exact = false,
  });

  final String? login;
  final String? videoId;
  final Duration? startAt;

  /// [startAt] wins over the saved position: the moment of a chat message
  /// (TWI-053).
  final bool exact;

  /// VOD title, when the caller knows it (the player's title line).
  final String? title;

  /// VOD chapters (TWI-008), when the caller knows them; the native player
  /// shows them on the scrubber (TWI-014).
  final List<TwitchChapter> chapters;

  bool get isLive => videoId == null;

  /// `twitch.tv` page: the deeplink of "Open on Twitch".
  String get url => isLive
      ? 'https://www.twitch.tv/$login' // l10n-ignore
      : 'https://www.twitch.tv/videos/$videoId'; // l10n-ignore
}

final _twitchLogin = RegExp(r'^[a-z0-9_]{1,25}$');

/// The stream or VOD of a `twitch.tv` page (`?t=95s`: where to start), as
/// one device sends it to another; null for any other page.
TwitchPlayTarget? twitchTargetOfUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !const {'twitch.tv', 'www.twitch.tv'}.contains(uri.host)) {
    return null;
  }
  final path = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (path.length == 2 && path[0] == 'videos') {
    if (!RegExp(r'^\d{1,20}$').hasMatch(path[1])) return null;
    final t = RegExp(r'^(\d{1,7})s$')
        .firstMatch(uri.queryParameters['t'] ?? '');
    return TwitchPlayTarget.vod(
      path[1],
      startAt: t == null ? null : Duration(seconds: int.parse(t[1]!)),
    );
  }
  if (path.length != 1) return null;
  final login = path[0].toLowerCase();
  return _twitchLogin.hasMatch(login) ? TwitchPlayTarget.live(login) : null;
}

/// The web view runtime a desktop lacks for the official embed (TWI-029):
/// "Open on Twitch" says what to install.
enum TwitchEmbedMissing { webView2, webKitGtk }

/// A player of the Twitch section: TWI-014 registers the native one, TWI-005
/// the official embed.
typedef TwitchPlayerHook = Future<void> Function(
  BuildContext context,
  TwitchPlayTarget target,
);

/// Chooses the player (TWI-004, ADR-0039/0041): store builds never play
/// natively; full builds do when the signed remote config allows it and a
/// native player is there. Otherwise the official embed, else "Open on
/// Twitch".
///
/// TWI-030: a kill-switch of the config (`twitch.gql_playback` or
/// `twitch.native_player`, by app version and platform) sends the app back
/// to the embed (TWI-029). Sub-only VODs always go to Twitch: we never
/// bypass the subscription (research 06 §2.4).
TwitchPlayRoute decideTwitchRoute({
  required bool fullBuild,
  required bool nativeAllowedByConfig,
  required bool hasNativePlayer,
  required bool hasEmbedPlayer,
  bool killSwitchHit = false,
  bool subOnly = false,
}) {
  if (subOnly) return TwitchPlayRoute.openOnTwitch;
  if (fullBuild && nativeAllowedByConfig && !killSwitchHit && hasNativePlayer) {
    return TwitchPlayRoute.native;
  }
  return hasEmbedPlayer ? TwitchPlayRoute.embed : TwitchPlayRoute.openOnTwitch;
}

class TwitchService extends ChangeNotifier {
  TwitchService({
    required this._backend,
    required this.preferences,
    DateTime Function()? clock,
    this.fullBuild = false,
    // Callers pass `nativeAllowedByConfig:` / `nativeKilledByConfig:`.
    this._nativeAllowedByConfig = false,
    this._nativeKilledByConfig = false,
  }) : clock = clock ?? DateTime.now;

  final TwitchBackend _backend;

  /// UI-076: once the section of the library is open, that one itself (the
  /// chat and the downloads need the core's).
  TwitchBackend get backend => switch (_backend) {
    LateTwitchBackend(:final opened?) => opened,
    final b => b,
  };

  /// UI-076: false when the section could not be opened in time: then
  /// [account] says nothing about a sign-in.
  bool get accountKnown => switch (_backend) {
    LateTwitchBackend(givenUp: true) => false,
    _ => true,
  };
  final Preferences preferences;
  final DateTime Function() clock;

  /// Native Twitch playback compiled in (`AppFlavor.twitchNative`).
  final bool fullBuild;

  /// The signed remote config allows native playback (`twitch.gql_playback`,
  /// `player = native`, no kill-switch).
  bool get nativeAllowedByConfig => _nativeAllowedByConfig;
  bool _nativeAllowedByConfig;

  /// A kill-switch of the config turns native playback off for this app
  /// version and platform (TWI-030): the embed plays instead.
  bool get nativeKilledByConfig => _nativeKilledByConfig;
  bool _nativeKilledByConfig;

  /// BUG-030: a newer signed config arrived while the app runs; the next
  /// player opened takes the route it decides, without a restart.
  void applyNativeConfig({required bool allowed, required bool killed}) {
    if (allowed == _nativeAllowedByConfig && killed == _nativeKilledByConfig) {
      return;
    }
    _nativeAllowedByConfig = allowed;
    _nativeKilledByConfig = killed;
    notifyListeners();
  }

  /// Players registered by TWI-014 (native) and TWI-005 (embed).
  TwitchPlayerHook? nativePlayer;
  TwitchPlayerHook? embedPlayer;

  /// BUG-065: clips in the native player (full builds); used only while
  /// [playRoute] is native, else the clip embed plays them.
  TwitchClipSource? clipSource;

  /// Set when the embed is not registered because the system's web view
  /// runtime is missing (WebView2 on Windows, WebKitGTK on Linux).
  TwitchEmbedMissing? embedMissing;

  /// BUG-061: a player registration still running (the embed checks its
  /// web view runtime after start). A link of the cold start that asks for
  /// a stream waits for it ([whenPlayersSettled]) instead of taking "Open on
  /// Twitch" for a player that is about to be there.
  bool get playersSettled => _playerSetups == 0;
  int _playerSetups = 0;
  Completer<void>? _playersSettled;

  /// Completes when no registration runs (at once if none does).
  Future<void> get whenPlayersSettled =>
      _playersSettled?.future ?? Future<void>.value();

  /// Runs [setup], a player registration; [whenPlayersSettled] waits for it.
  Future<T> settingUpPlayers<T>(Future<T> Function() setup) async {
    _playerSetups++;
    _playersSettled ??= Completer<void>();
    try {
      return await setup();
    } finally {
      if (--_playerSetups == 0) {
        final done = _playersSettled;
        _playersSettled = null;
        done?.complete();
      }
    }
  }

  TwitchPlayRoute get playRoute => routeFor();

  /// The route for one item; [subOnly] VODs open on Twitch.
  TwitchPlayRoute routeFor({bool subOnly = false}) => decideTwitchRoute(
    fullBuild: fullBuild,
    nativeAllowedByConfig: nativeAllowedByConfig,
    killSwitchHit: nativeKilledByConfig,
    hasNativePlayer: nativePlayer != null,
    hasEmbedPlayer: embedPlayer != null,
    subOnly: subOnly,
  );

  /// A player saved VOD progress (TWI-005): Continue rows read it again.
  void progressChanged() => notifyListeners();

  static const newVodDays = 14;
  static const soonDays = 7;
  static const _maxChannels = 24;

  List<TwitchFavorite> _favorites = const [];
  final Map<String, TwitchChannel> _channels = {};
  final Map<String, TwitchStream> _live = {};
  TwitchFavoriteSort _sort = TwitchFavoriteSort.liveFirst;
  TwitchFavoriteFilter _filter = TwitchFavoriteFilter.all;
  bool _liveKnown = false;

  /// Browse (TWI-034): the stored language choice and recent searches.
  String? _browseLanguage;
  List<String> _recentSearches = const [];
  static const maxRecentSearches = 8;
  static const categoriesPageSize = 40;
  static const streamsPageSize = 30;

  List<TwitchFavorite> get favorites => _favorites;
  TwitchFavoriteSort get sort => _sort;
  TwitchFavoriteFilter get filter => _filter;
  TwitchAccount? get account => backend.account;
  bool get canSignIn => backend.canSignIn;

  /// Live status is known (Helix reachable).
  bool get liveKnown => _liveKnown;

  // ----- own account (TWI-032) --------------------------------------------

  /// How long the own name and avatar are kept before Helix is asked again
  /// (the TWI-007 cache rule).
  static const accountProfileMaxAge = Duration(hours: 24);

  TwitchAccountProfile? _profile;
  Future<void>? _profileFetch;

  /// Called once a sign-in is confirmed and the profile is known (the
  /// profile avatar, UI-015).
  Future<void> Function(TwitchAccountProfile profile)? onSignedIn;

  /// Called after every fetch of the own profile (a new avatar on Twitch
  /// reaches the profiles that show it).
  Future<void> Function(TwitchAccountProfile profile)? onProfileFetched;

  /// Called after signing out (or a sign-in that expired) with the user
  /// id that left: the profile avatar goes back.
  Future<void> Function(String userId)? onSignedOut;

  /// The signed-in user's name and avatar; null before Helix answered.
  TwitchAccountProfile? get accountProfile {
    final p = _profile;
    return p != null && p.userId == account?.userId ? p : null;
  }

  /// The name to show for the account: display name, else the login.
  String? get accountName => accountProfile?.displayName ?? account?.login;

  /// Avatar URL of [userId] when it is the signed-in user (profile avatars
  /// of this device use the fresh one).
  String? avatarOf(String userId) {
    final p = accountProfile;
    return p != null && p.userId == userId ? p.avatarUrl : null;
  }

  /// Fetches the own name and avatar from Helix (`GET /helix/users` with
  /// the user token, no new scope) when they are older than
  /// [accountProfileMaxAge] or [force]d. A sign-in Twitch no longer
  /// accepts (401 after a failed refresh) signs out. Other errors keep
  /// what is cached.
  Future<void> refreshAccount({bool force = false}) async {
    // One fetch at a time; a forced one waits and then asks again.
    for (
      var running = _profileFetch;
      running != null;
      running = _profileFetch
    ) {
      await running;
      if (!force) return;
    }
    final f = _refreshAccount(force);
    _profileFetch = f;
    try {
      await f;
    } finally {
      if (identical(_profileFetch, f)) _profileFetch = null;
    }
  }

  Future<void> _refreshAccount(bool force) async {
    final a = account;
    if (a == null) return;
    final p = accountProfile;
    if (!force &&
        p != null &&
        clock().difference(p.fetchedAt) < accountProfileMaxAge) {
      return;
    }
    try {
      final users = await backend.users(ids: [a.userId]);
      final me = users.where((u) => u.userId == a.userId).firstOrNull;
      if (me == null) return;
      _profile = TwitchAccountProfile(
        userId: a.userId,
        login: me.login,
        displayName: me.displayName.isEmpty ? me.login : me.displayName,
        avatarUrl: me.avatarUrl,
        fetchedAt: clock(),
      );
      await preferences.write(
        Preferences.twitchAccountProfile,
        jsonEncode(_profile!.toJson()),
      );
      notifyListeners();
      try {
        await onProfileFetched?.call(_profile!);
      } catch (e) {
        debugPrint('Twitch avatar not passed to the profiles: $e');
      }
    } on TwitchUnavailable catch (e) {
      if (e.reason == TwitchUnavailableReason.signIn) {
        // The token is gone on Twitch's side: sign out here too.
        debugPrint('Twitch sign-in expired: signing out');
        try {
          await signOut();
        } on Object catch (_) {
          // Revoking a dead token may fail; the account is gone anyway.
        }
      } else {
        debugPrint('Twitch own profile not refreshed: ${e.reason.name}');
      }
    }
  }

  Future<void> _forgetProfile() async {
    _profile = null;
    await preferences.write(Preferences.twitchAccountProfile, null);
  }

  Future<void> init() async {
    await initLocal();
    await initAccount();
  }

  /// What is kept on this device: the favourites, the lists' settings.
  Future<void> initLocal() async {
    final cached = await preferences.read(Preferences.twitchAccountProfile);
    if (cached != null) {
      try {
        _profile = TwitchAccountProfile.fromJson(jsonDecode(cached));
      } catch (_) {
        _profile = null;
      }
    }
    final raw = await preferences.read(Preferences.twitchFavorites);
    if (raw != null) {
      try {
        _favorites = [
          for (final j in jsonDecode(raw) as List) ?TwitchFavorite.fromJson(j),
        ];
      } catch (_) {
        _favorites = const [];
      }
    }
    final sortPref = await preferences.read(Preferences.twitchFavoritesSort);
    final filterPref = await preferences.read(
      Preferences.twitchFavoritesFilter,
    );
    _sort = TwitchFavoriteSort.values.firstWhere(
      (s) => s.name == sortPref,
      orElse: () => TwitchFavoriteSort.liveFirst,
    );
    _filter = TwitchFavoriteFilter.values.firstWhere(
      (f) => f.name == filterPref,
      orElse: () => TwitchFavoriteFilter.all,
    );
    _browseLanguage = await preferences.read(Preferences.twitchBrowseLanguage);
    final recent = await preferences.read(Preferences.twitchRecentSearches);
    if (recent != null) {
      try {
        _recentSearches = [
          for (final q in jsonDecode(recent) as List)
            if (q is String && q.trim().isNotEmpty) q,
        ].take(maxRecentSearches).toList();
      } catch (_) {
        _recentSearches = const [];
      }
    }
    notifyListeners();
  }

  /// The signed-in account, once the backend is open: before that there is
  /// none to see, and its cached profile must stay.
  Future<void> initAccount() async {
    if (_profile != null && account == null && accountKnown) {
      await _forgetProfile();
    }
    notifyListeners();
    // At start: at most once a day (refreshAccount checks the age).
    if (account != null) unawaited(refreshAccount());
  }

  Future<void> _save() => preferences.write(
    Preferences.twitchFavorites,
    _favorites.isEmpty
        ? null
        : jsonEncode([for (final f in _favorites) f.toJson()]),
  );

  bool isFavorite(String login) => _favorites.any((f) => f.login == login);

  /// The channel known for [login]: from Helix, the cache or the favourite.
  TwitchChannel channelOf(String login) {
    final known = _channels[login];
    if (known != null) return known;
    final f = _favorites.where((f) => f.login == login).firstOrNull;
    return TwitchChannel(
      login: login,
      displayName: f?.displayName ?? login,
      userId: f?.userId,
      avatarUrl: f?.avatarUrl,
    );
  }

  TwitchStream? liveOf(TwitchChannel c) =>
      c.userId == null ? null : _live[c.userId];

  /// Adds a favourite; works without a Twitch login. A channel added by
  /// name ([TwitchChannel.userId] null) is resolved by [refresh].
  Future<void> addFavorite(TwitchChannel channel) async {
    if (isFavorite(channel.login)) return;
    _channels[channel.login] = channel;
    _favorites = [
      ..._favorites,
      TwitchFavorite(
        login: channel.login,
        userId: channel.userId,
        displayName: channel.displayName,
        avatarUrl: channel.avatarUrl,
        addedAt: clock(),
      ),
    ];
    await _save();
    notifyListeners();
    await _syncFavorite(channel, true);
  }

  /// Adds a favourite by channel name (`login`, `@login` or a
  /// `twitch.tv/login` link). Returns false for an invalid name.
  Future<bool> addFavoriteByName(String input) async {
    final login = normalizeLogin(input);
    if (login == null) return false;
    await addFavorite(channelOf(login));
    unawaited(refresh());
    return true;
  }

  Future<void> removeFavorite(String login) async {
    final channel = channelOf(login);
    _favorites = [
      for (final f in _favorites)
        if (f.login != login) f,
    ];
    await _save();
    notifyListeners();
    await _syncFavorite(channel, false);
  }

  Future<void> toggleFavorite(TwitchChannel channel) =>
      isFavorite(channel.login)
      ? removeFavorite(channel.login)
      : addFavorite(channel);

  Future<void> setPinned(String login, bool pinned) async {
    _favorites = [
      for (final f in _favorites)
        f.login == login ? f.copyWith(pinned: pinned) : f,
    ];
    await _save();
    notifyListeners();
  }

  /// Whether the "X is live" bell of favourite [login] is on (TWI-009).
  bool notifyOf(String login) =>
      _favorites.where((f) => f.login == login).firstOrNull?.notify ?? false;

  /// Turns the "X is live" bell of favourite [login] on or off; local to
  /// this device.
  Future<void> setNotify(String login, bool notify) async {
    if (!isFavorite(login) || notifyOf(login) == notify) return;
    _favorites = [
      for (final f in _favorites)
        f.login == login ? f.copyWith(notify: notify) : f,
    ];
    await _save();
    notifyListeners();
    try {
      await backend.syncNotify(channelOf(login), notify);
    } catch (e) {
      debugPrint('Twitch bell not mirrored: $e');
    }
  }

  Future<void> setSort(TwitchFavoriteSort sort) async {
    _sort = sort;
    await preferences.write(Preferences.twitchFavoritesSort, sort.name);
    notifyListeners();
  }

  Future<void> setFilter(TwitchFavoriteFilter filter) async {
    _filter = filter;
    await preferences.write(Preferences.twitchFavoritesFilter, filter.name);
    notifyListeners();
  }

  Future<void> _syncFavorite(TwitchChannel c, bool on) async {
    try {
      await backend.syncFavorite(c, on);
    } catch (e) {
      debugPrint('Twitch favourite not synced: $e');
    }
  }

  /// Favourites with their channel and live stream, in the chosen order.
  List<TwitchFavoriteEntry> favoriteEntries({
    TwitchFavoriteSort? sort,
    TwitchFavoriteFilter? filter,
  }) {
    final entries = [
      for (final f in _favorites)
        TwitchFavoriteEntry(
          favorite: f,
          channel: channelOf(f.login),
          live: liveOf(channelOf(f.login)),
        ),
    ];
    return sortFavorites(entries, sort ?? _sort, filter ?? _filter);
  }

  /// Resolves favourites added by name, refreshes profiles and live status
  /// from Helix. Without a login only cached profiles are used.
  Future<void> refresh() async {
    await refreshAccount();
    if (account == null) {
      await _fromCache();
      _liveKnown = false;
      notifyListeners();
      return;
    }
    try {
      final logins = [for (final f in _favorites) f.login];
      if (logins.isNotEmpty) {
        final users = await backend.users(logins: logins);
        _remember(users);
        var changed = false;
        _favorites = [
          for (final f in _favorites)
            if (_channels[f.login] case final c? when c.userId != null)
              _resolved(f, c, () => changed = true)
            else
              f,
        ];
        if (changed) await _save();
      }
      final ids = [for (final f in _favorites) ?_channels[f.login]?.userId];
      final streams = await backend.liveStreams(ids);
      _live
        ..clear()
        ..addEntries(streams.map((s) => MapEntry(s.userId, s)));
      final now = clock();
      for (final s in streams) {
        final c = _channels[s.login];
        if (c != null) _channels[s.login] = c.copyWith(lastLiveAt: now);
      }
      _liveKnown = true;
    } on TwitchUnavailable catch (e) {
      debugPrint('Twitch refresh: $e');
      _liveKnown = false;
    }
    notifyListeners();
  }

  TwitchFavorite _resolved(
    TwitchFavorite f,
    TwitchChannel c,
    void Function() changed,
  ) {
    final next = f.copyWith(
      userId: c.userId,
      displayName: c.displayName,
      avatarUrl: c.avatarUrl,
    );
    if (next.userId != f.userId ||
        next.displayName != f.displayName ||
        next.avatarUrl != f.avatarUrl) {
      changed();
      if (f.userId == null) unawaited(_syncFavorite(c, true));
    }
    return next;
  }

  void _remember(Iterable<TwitchChannel> channels) {
    for (final c in channels) {
      _channels[c.login] = c;
    }
  }

  Future<void> _fromCache() async {
    for (final f in _favorites) {
      if (_channels.containsKey(f.login)) continue;
      try {
        final hits = await backend.searchCached(f.login);
        _remember(hits.where((c) => c.login == f.login));
      } catch (_) {}
    }
  }

  // ----- Home --------------------------------------------------------------

  Future<TwitchHome> home() async {
    await refresh();
    final favorites = favoriteEntries(filter: TwitchFavoriteFilter.all);
    final online = _liveKnown;
    final live = <String, TwitchStream>{
      for (final s in favorites.map((e) => e.live).nonNulls) s.userId: s,
    };
    if (online) {
      try {
        final followed = await backend.followed();
        _remember(followed);
        _setFollowed(followed);
        final missing = [
          for (final c in followed)
            if (c.userId != null && !live.containsKey(c.userId)) c.userId!,
        ];
        for (final s in await backend.liveStreams(missing)) {
          live[s.userId] = s;
        }
      } on TwitchUnavailable catch (e) {
        debugPrint('Twitch follows: $e');
      }
    }
    final pinned = {
      for (final e in favorites)
        if (e.favorite.pinned) ?e.channel.userId,
    };
    final liveList = live.values.toList()
      ..sort((a, b) {
        final p =
            (pinned.contains(b.userId) ? 1 : 0) -
            (pinned.contains(a.userId) ? 1 : 0);
        return p != 0 ? p : b.viewers.compareTo(a.viewers);
      });

    final now = clock();
    final channels = [
      for (final e in favorites)
        if (e.channel.userId != null) e.channel,
    ].take(_maxChannels).toList();
    final vods = <TwitchVideo>[];
    final soon = <TwitchUpcoming>[];
    for (final c in channels) {
      final id = c.userId!;
      try {
        final list = online
            ? await backend.videos(id, type: TwitchVideoType.archive, limit: 5)
            : await backend.cachedVideos(id);
        vods.addAll(
          list.where(
            (v) =>
                now.difference(v.publishedAt) <
                const Duration(days: newVodDays),
          ),
        );
      } on TwitchUnavailable catch (e) {
        debugPrint('Twitch VODs of ${c.login}: $e');
      }
      if (!online) continue;
      try {
        for (final s in await backend.schedule(id)) {
          if (s.canceled || s.start.isBefore(now)) continue;
          if (s.start.difference(now) > const Duration(days: soonDays)) {
            continue;
          }
          if (live.containsKey(id)) continue;
          soon.add(TwitchUpcoming(channel: c, segment: s));
        }
      } on TwitchUnavailable catch (e) {
        debugPrint('Twitch schedule of ${c.login}: $e');
      }
    }
    vods.sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
    final newVods = await _withChapters(vods.take(20).toList());
    soon.sort((a, b) => a.segment.start.compareTo(b.segment.start));

    final continueVods = await _continueVideos();
    return TwitchHome(
      favorites: favoriteEntries(),
      live: liveList,
      continueVods: continueVods,
      newVods: newVods,
      soon: soon,
      categories: _categories(liveList, newVods),
      liveKnown: online,
    );
  }

  Future<List<TwitchVideo>> _withChapters(List<TwitchVideo> vods) async {
    final out = <TwitchVideo>[];
    for (final v in vods) {
      if (v.chapters.isNotEmpty) {
        out.add(v);
        continue;
      }
      try {
        out.add(v.copyWith(chapters: await backend.chapters(v.id)));
      } catch (_) {
        out.add(v);
      }
    }
    await _fillBareVods(out);
    return out;
  }

  List<TwitchCategoryEntry> _categories(
    List<TwitchStream> live,
    List<TwitchVideo> vods,
  ) {
    final counts = <String, (TwitchCategory, int)>{};
    void add(String? id, String? name, String? art) {
      if (id == null || name == null || name.isEmpty) return;
      final (c, n) =
          counts[id] ?? (TwitchCategory(id: id, name: name, boxArtUrl: art), 0);
      counts[id] = (c, n + 1);
    }

    for (final s in live) {
      add(s.gameId, s.gameName, null);
    }
    for (final v in vods) {
      for (final id in {for (final c in v.chapters) c.gameId}) {
        final c = v.chapters.firstWhere((c) => c.gameId == id);
        add(c.gameId, c.gameName, c.boxArtUrl);
      }
    }
    final list =
        [
          for (final (c, n) in counts.values)
            TwitchCategoryEntry(category: c, count: n),
        ]..sort((a, b) {
          final c = b.count.compareTo(a.count);
          return c != 0 ? c : a.category.name.compareTo(b.category.name);
        });
    return list;
  }

  Future<List<TwitchVideo>> _continueVideos() async => [
    for (final c in await _continueCards(withCategory: false)) c.video,
  ];

  /// The started VODs with what Home's Continue card shows of them
  /// (DSN-033): the core cache first, else the snapshot [rememberVod]
  /// kept on this device, else only the id and the position. With
  /// [withCategory] the category comes from the stored chapters, once
  /// per VOD and session.
  Future<List<_ContinueVod>> _continueCards({bool withCategory = true}) async {
    final List<TwitchProgressEntry> rows;
    try {
      rows = await backend.continueVods();
    } catch (e) {
      debugPrint('Twitch Continue: $e');
      return const [];
    }
    final meta = await _readVodMeta();
    if (withCategory) {
      await Future.wait([
        for (final r in rows)
          if (r.video != null && !_vodCategory.containsKey(r.videoId))
            _loadVodCategory(r.videoId),
      ]);
    }
    final out = <_ContinueVod>[];
    final lookups = <String>{};
    for (final r in rows) {
      final m = _VodMeta.of(meta[r.videoId]);
      final cached = r.video;
      if (cached == null && m == null) {
        // Known only by its position: filled in once the VOD shows up in a
        // loaded list ([_withChapters]), or now from its channel's VODs.
        _bareVods.add(r.videoId);
        if (r.channel?.userId case final id?) lookups.add(id);
      }
      final login = cached?.login ?? r.channel?.login ?? m?.login ?? '';
      final video =
          cached ??
          TwitchVideo(
            id: r.videoId,
            userId: r.channel?.userId ?? m?.userId ?? '',
            login: login,
            displayName: r.channel?.displayName ?? m?.name ?? '',
            title: m?.title ?? '',
            publishedAt: m?.publishedAt ?? r.progress.updatedAt,
            duration:
                m?.duration ?? Duration(milliseconds: r.progress.durationMs),
            thumbnailUrl: m?.thumbnailUrl,
          );
      final channelAvatar = login.isEmpty ? null : channelOf(login).avatarUrl;
      out.add(
        _ContinueVod(
          video: video.copyWith(progress: r.progress),
          avatarUrl: r.channel?.avatarUrl ?? channelAvatar ?? m?.avatarUrl,
          category: _vodCategory[r.videoId] ?? m?.category,
          airedAt: cached?.publishedAt ?? m?.publishedAt,
        ),
      );
    }
    lookups.removeAll(_bareLookups);
    if (lookups.isNotEmpty && account != null) {
      _bareLookups.addAll(lookups);
      unawaited(_lookUpBareVods(lookups));
    }
    return out;
  }

  /// The category of a cached VOD from its chapters; a finished VOD's
  /// chapters do not change, so one look per session.
  Future<void> _loadVodCategory(String videoId) async {
    try {
      final chapters = await backend.chapters(videoId);
      _vodCategory[videoId] = chapters
          .map((c) => c.gameName)
          .nonNulls
          .firstOrNull;
    } catch (e) {
      debugPrint('Twitch Continue chapters: $e');
    }
  }

  final _vodCategory = <String, String?>{};

  /// Continue VODs known only by id and position (DSN-033).
  final _bareVods = <String>{};

  /// Channels whose VODs were already asked for a bare Continue VOD.
  final _bareLookups = <String>{};

  Future<void> _lookUpBareVods(Set<String> userIds) async {
    for (final id in userIds) {
      try {
        await _withChapters(
          await backend.videos(id, type: TwitchVideoType.archive),
        );
      } catch (e) {
        debugPrint('Twitch Continue VODs of $id: $e');
      }
    }
  }

  /// Keeps a snapshot of every listed VOD that Continue knows only by its
  /// position (DSN-033): a VOD resumed from Home, never opened from a list
  /// since, gets its title, channel and thumbnail back.
  Future<void> _fillBareVods(List<TwitchVideo> vods) async {
    if (_bareVods.isEmpty) return;
    var filled = false;
    for (final v in vods) {
      if (!_bareVods.contains(v.id)) continue;
      if (v.title.isEmpty && v.displayName.isEmpty) continue;
      _bareVods.remove(v.id);
      await rememberVod(v);
      filled = true;
    }
    if (filled) notifyListeners();
  }

  /// Snapshots of played VODs by video id, oldest first (DSN-033); one
  /// read shared by every caller.
  Future<Map<String, Map<String, Object?>>>? _vodMeta;

  /// How many VOD snapshots this device keeps.
  static const vodMetaLimit = 40;

  Future<Map<String, Map<String, Object?>>> _readVodMeta() =>
      _vodMeta ??= _loadVodMeta();

  Future<Map<String, Map<String, Object?>>> _loadVodMeta() async {
    final out = <String, Map<String, Object?>>{};
    try {
      final raw = await preferences.read(Preferences.twitchVodMeta);
      final json = raw == null ? null : jsonDecode(raw);
      if (json is Map) {
        for (final e in json.entries) {
          if (e.value case final Map<String, Object?> v) out['${e.key}'] = v;
        }
      }
    } catch (e) {
      debugPrint('Twitch VOD snapshots: $e');
    }
    return out;
  }

  /// Remembers what Home's Continue card shows of [video] (DSN-033): its
  /// title, channel, avatar, thumbnail, category and air date, so a VOD
  /// the core cache does not know (played without a Twitch sign-in, from
  /// a link, from the start of a live stream) is still a readable card.
  /// Called when a VOD starts playing and when a listed VOD fills a bare
  /// Continue card.
  Future<void> rememberVod(TwitchVideo video) async {
    if (video.title.isEmpty && video.displayName.isEmpty) return;
    final meta = await _readVodMeta();
    final category = video.chapters.map((c) => c.gameName).nonNulls;
    meta
      ..remove(video.id)
      ..[video.id] = _VodMeta(
        title: video.title,
        login: video.login,
        userId: video.userId,
        name: video.displayName,
        thumbnailUrl: video.thumbnailUrl,
        avatarUrl: video.login.isEmpty
            ? null
            : channelOf(video.login).avatarUrl,
        category: category.firstOrNull,
        publishedAt: video.publishedAt,
        duration: video.duration,
      ).toJson();
    while (meta.length > vodMetaLimit) {
      meta.remove(meta.keys.first);
    }
    try {
      await preferences.write(Preferences.twitchVodMeta, jsonEncode(meta));
    } catch (e) {
      debugPrint('Twitch VOD snapshots: $e');
    }
  }

  /// Twitch VODs for the app's shared Continue row (UI-007 hook): emits
  /// now and after every change of the section; nothing while [enabled]
  /// (the Settings switch of the section) is off.
  Stream<List<ContinueEntry>> continueEntries({
    ValueListenable<bool>? enabled,
  }) {
    late StreamController<List<ContinueEntry>> c;
    Future<void> emit() async {
      if (enabled != null && !enabled.value) {
        if (!c.isClosed) c.add(const []);
        return;
      }
      final vods = await _continueCards();
      if (c.isClosed) return;
      c.add([
        for (final v in vods)
          if (v.video.progress case final Progress p)
            ContinueEntry(
              kind: ContinueKind.twitchVod,
              id: v.video.key,
              title: v.video.title.isNotEmpty
                  ? v.video.title
                  : v.video.displayName,
              progress: p,
              imageUrl: twitchImage(v.video.thumbnailUrl, 640, 360),
              subtitle: v.video.displayName.isEmpty
                  ? null
                  : v.video.displayName,
              channelName: v.video.displayName.isNotEmpty
                  ? v.video.displayName
                  : (v.video.login.isEmpty ? null : v.video.login),
              channelAvatarUrl: v.avatarUrl,
              category: v.category,
              airedAt: v.airedAt,
            ),
      ]);
    }

    void listener() => unawaited(emit());
    c = StreamController<List<ContinueEntry>>(
      onListen: () {
        addListener(listener);
        enabled?.addListener(listener);
        unawaited(emit());
      },
      onCancel: () {
        removeListener(listener);
        enabled?.removeListener(listener);
      },
    );
    return c.stream;
  }

  // ----- Follow on Twitch (TWI-033, ADR-0177) --------------------------------

  /// Logins the signed-in user follows on Twitch, as Helix last said
  /// (`channels/followed`); null: not known yet.
  Set<String>? _followed;
  String? _followedOf;

  /// Whether the signed-in user follows [login] on Twitch: null without a
  /// sign-in or before the first `channels/followed` answer. Helix can only
  /// read follows; following happens on Twitch itself (ADR-0177).
  bool? followsOnTwitch(String login) {
    final a = account;
    if (a == null || _followedOf != a.userId) return null;
    return _followed?.contains(login);
  }

  /// The channels the signed-in user follows, in the order of the last
  /// `channels/followed` answer (Home asks for it on every load); null
  /// signed out or before that answer. The followed rail (TWI-047) reads
  /// it instead of asking Helix again.
  List<TwitchChannel>? get followedChannels {
    final a = account;
    final followed = _followed;
    if (a == null || followed == null || _followedOf != a.userId) return null;
    return [for (final login in followed) channelOf(login)];
  }

  void _setFollowed(List<TwitchChannel> followed) {
    final next = {for (final c in followed) c.login};
    final of = account?.userId;
    if (of == _followedOf && setEquals(next, _followed)) return;
    _followed = next;
    _followedOf = of;
    notifyListeners();
  }

  /// Asks Helix again whom the user follows (after the user came back from
  /// Twitch). Returns [followsOnTwitch] of [login]; null when offline or
  /// signed out.
  Future<bool?> refreshFollowed([String? login]) async {
    if (account == null) return null;
    try {
      final followed = await backend.followed();
      _remember(followed);
      _setFollowed(followed);
    } on TwitchUnavailable catch (e) {
      debugPrint('Twitch follows: $e');
      return null;
    }
    return login == null ? null : followsOnTwitch(login);
  }

  // ----- Following, channel page, search, categories -----------------------

  /// Channels the signed-in user follows with live status.
  Future<List<TwitchFavoriteEntry>> following({
    TwitchFavoriteSort? sort,
    TwitchFavoriteFilter? filter,
  }) async {
    final followed = await backend.followed();
    _remember(followed);
    _setFollowed(followed);
    final streams = await backend.liveStreams([
      for (final c in followed) ?c.userId,
    ]);
    for (final s in streams) {
      _live[s.userId] = s;
    }
    final now = clock();
    return sortFavorites(
      [
        for (final c in followed)
          TwitchFavoriteEntry(
            favorite: TwitchFavorite(login: c.login, addedAt: now),
            channel: c,
            live: liveOf(c),
          ),
      ],
      sort ?? _sort,
      filter ?? _filter,
    );
  }

  Future<TwitchChannelPage> channelPage(TwitchChannel channel) async {
    var c = _channels[channel.login] ?? channel;
    // DSN-033: a VOD played from here keeps the channel's avatar on Home's
    // Continue card, favourite or not.
    if (c.avatarUrl != null) _channels.putIfAbsent(c.login, () => c);
    if (account != null) {
      try {
        if (c.userId == null) {
          final users = await backend.users(logins: [c.login]);
          _remember(users);
          c = _channels[c.login] ?? c;
        }
        final id = c.userId;
        if (id != null) {
          final live = await backend.liveStreams([id]);
          if (live.isNotEmpty) _live[id] = live.first;
          final vods = await backend.videos(id, type: TwitchVideoType.archive);
          final highlights = await backend.videos(
            id,
            type: TwitchVideoType.highlight,
          );
          final clips = await backend.clips(id);
          final schedule = await backend.schedule(id);
          return TwitchChannelPage(
            channel: c,
            live: live.firstOrNull,
            vods: await _withChapters(vods),
            highlights: highlights,
            clips: clips,
            schedule: [
              for (final s in schedule)
                if (!s.canceled && s.start.isAfter(clock())) s,
            ],
            online: true,
          );
        }
      } on TwitchUnavailable catch (e) {
        debugPrint('Twitch channel ${c.login}: $e');
      }
    }
    final id = c.userId;
    final cached = id == null
        ? const <TwitchVideo>[]
        : await backend.cachedVideos(id).catchError((_) => <TwitchVideo>[]);
    return TwitchChannelPage(
      channel: c,
      vods: await _withChapters([
        for (final v in cached)
          if (v.type == TwitchVideoType.archive) v,
      ]),
      highlights: [
        for (final v in cached)
          if (v.type == TwitchVideoType.highlight) v,
      ],
    );
  }

  // ----- Browse (TWI-034) ----------------------------------------------------

  /// One page of the most watched categories (needs a sign-in).
  Future<TwitchPage<TwitchCategory>> topCategories({String? cursor}) =>
      backend.topCategories(cursor: cursor, limit: categoriesPageSize);

  /// One page of live streams of [category], most viewers first, in
  /// [language] (ISO 639-1; null = every language). The channels' avatars
  /// come along when Helix has them (best effort).
  Future<TwitchPage<TwitchStream>> categoryStreams(
    TwitchCategory category, {
    String? language,
    String? cursor,
  }) async {
    final page = await backend.categoryStreams(
      category.id,
      language: language,
      cursor: cursor,
      limit: streamsPageSize,
    );
    for (final s in page.items) {
      _live[s.userId] = s;
    }
    final missing = [
      for (final s in page.items)
        if (_channels[s.login]?.avatarUrl == null) s.userId,
    ];
    if (missing.isNotEmpty) {
      try {
        _remember(await backend.users(ids: missing));
      } on TwitchUnavailable catch (e) {
        debugPrint('Twitch browse: avatars: $e');
      }
    }
    return page;
  }

  /// The broadcast language of category pages: the stored choice, else
  /// the UI language [uiLanguage]; null = all languages.
  String? browseLanguage(String uiLanguage) => switch (_browseLanguage) {
    null || '' => uiLanguage,
    '*' => null,
    final code => code,
  };

  /// Stores the language of category pages (null = all languages); the UI
  /// language itself is stored as "follow the UI language".
  Future<void> setBrowseLanguage(String? code, {required String uiLanguage}) {
    _browseLanguage = code == null ? '*' : (code == uiLanguage ? null : code);
    notifyListeners();
    return preferences.write(Preferences.twitchBrowseLanguage, _browseLanguage);
  }

  /// Recent searches of the section, newest first (this device only).
  List<String> get recentSearches => _recentSearches;

  Future<void> rememberSearch(String query) async {
    final q = query.trim();
    if (q.length < 2) return;
    final lower = q.toLowerCase();
    _recentSearches = [
      q,
      for (final r in _recentSearches)
        if (r.toLowerCase() != lower) r,
    ].take(maxRecentSearches).toList();
    notifyListeners();
    await preferences.write(
      Preferences.twitchRecentSearches,
      jsonEncode(_recentSearches),
    );
  }

  Future<void> clearRecentSearches() async {
    _recentSearches = const [];
    notifyListeners();
    await preferences.write(Preferences.twitchRecentSearches, null);
  }

  /// Channels and categories. Without a login: the favourites and the
  /// library cache, plus "Add channel `name`". Channels on air come first,
  /// most viewers first (TWI-034).
  Future<TwitchSearchResults> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const TwitchSearchResults();
    final online = account != null;
    final channels = <String, TwitchChannel>{};
    final categories = <TwitchCategory>[];
    final lower = q.toLowerCase();
    for (final f in _favorites) {
      final c = channelOf(f.login);
      if (c.login.contains(lower) ||
          c.displayName.toLowerCase().contains(lower)) {
        channels[c.login] = c;
      }
    }
    try {
      final found = online
          ? await backend.searchChannels(q)
          : await backend.searchCached(q);
      _remember(found);
      for (final c in found) {
        channels.putIfAbsent(c.login, () => c);
      }
      if (online) {
        // Search results know "live" but not the viewers: ask once.
        final ids = [for (final c in channels.values) ?c.userId];
        if (ids.isNotEmpty) {
          final streams = await backend.liveStreams(ids);
          _live.removeWhere((id, _) => ids.contains(id));
          for (final s in streams) {
            _live[s.userId] = s;
          }
        }
        categories.addAll(await backend.searchCategories(q));
      }
    } on TwitchUnavailable catch (e) {
      debugPrint('Twitch search: $e');
    }
    final login = normalizeLogin(q);
    final found = channels.values.toList();
    final order = {for (final (i, c) in found.indexed) c.login: i};
    found.sort((a, b) {
      final la = liveOf(a), lb = liveOf(b);
      if ((la == null) != (lb == null)) return la == null ? 1 : -1;
      if (la != null && lb != null && la.viewers != lb.viewers) {
        return lb.viewers.compareTo(la.viewers);
      }
      return order[a.login]!.compareTo(order[b.login]!);
    });
    return TwitchSearchResults(
      channels: found,
      categories: categories,
      addByName: login != null && !channels.containsKey(login) ? login : null,
      online: online,
    );
  }

  /// VODs of the favourites with a chapter in [category] (TWI-008).
  Future<List<TwitchVideo>> categoryVideos(TwitchCategory category) async {
    try {
      return await _withChapters(await backend.categoryVideos(category.id));
    } on TwitchUnavailable {
      return const [];
    }
  }

  // ----- sign-in -------------------------------------------------------------

  Future<TwitchDeviceLogin> startLogin({
    bool chat = false,
    bool clips = false,
  }) => backend.startLogin(chat: chat, clips: clips);

  // ----- clips (TWI-040) -----------------------------------------------------

  /// The signed-in account may make clips (`clips:edit`). No network.
  bool get canMakeClips => backend.canMakeClips;

  /// Channels (by login) whose clips are off, with Twitch's reason: the
  /// button stays off until the app restarts.
  final Map<String, String> _clipsOff = {};

  /// Why clips of [login] are off, or null.
  String? clipsOffReason(String login) => _clipsOff[login];

  /// Channels a clip is being made of: one press at a time.
  final Set<String> _clipping = {};

  /// A clip of [login] is being made.
  bool clipping(String login) => _clipping.contains(login);

  /// Makes a clip of the live stream of [login] (TWI-040).
  Future<TwitchClipResult> makeClip(String login) async {
    _clipping.add(login);
    notifyListeners();
    try {
      return await _makeClip(login);
    } finally {
      _clipping.remove(login);
      notifyListeners();
    }
  }

  Future<TwitchClipResult> _makeClip(String login) async {
    try {
      var userId = channelOf(login).userId;
      if (userId == null) {
        final found = await backend.users(logins: [login]);
        for (final c in found) {
          _channels[c.login] = c;
        }
        userId = found.where((c) => c.login == login).firstOrNull?.userId;
      }
      if (userId == null) {
        return const TwitchClipResult(TwitchClipOutcome.offline);
      }
      final r = await backend.makeClip(userId);
      if (r.outcome == TwitchClipOutcome.disabled) _clipsOff[login] = r.message;
      return r;
    } on TwitchUnavailable catch (e) {
      return TwitchClipResult(switch (e.reason) {
        TwitchUnavailableReason.signedOut ||
        TwitchUnavailableReason.signIn => TwitchClipOutcome.signInRequired,
        TwitchUnavailableReason.network => TwitchClipOutcome.network,
        // The family's renewed sign-in is on its way: try again shortly.
        TwitchUnavailableReason.awaitingSync => TwitchClipOutcome.failed,
        _ => TwitchClipOutcome.failed,
      });
    }
  }

  /// Polls once; on success refreshes the section.
  Future<TwitchAccount?> pollLogin() async {
    final a = await backend.pollLogin();
    if (a != null) {
      notifyListeners();
      // TWI-032: the own name and avatar right after signing in.
      await refreshAccount(force: true);
      final p = accountProfile;
      if (p != null) {
        try {
          await onSignedIn?.call(p);
        } catch (e) {
          debugPrint('Twitch avatar not set on the profile: $e');
        }
      }
      unawaited(refresh());
    }
    return a;
  }

  Future<void> signOut() async {
    final userId = account?.userId ?? _profile?.userId;
    try {
      await backend.signOut();
    } finally {
      await _forgetProfile();
      _live.clear();
      _followed = null;
      _liveKnown = false;
      notifyListeners();
      if (userId != null) {
        try {
          await onSignedOut?.call(userId);
        } catch (e) {
          debugPrint('Profile avatar not restored: $e');
        }
      }
    }
  }
}

/// A started VOD with what the Continue card shows (DSN-033).
class _ContinueVod {
  const _ContinueVod({
    required this.video,
    this.avatarUrl,
    this.category,
    this.airedAt,
  });

  final TwitchVideo video;
  final String? avatarUrl;
  final String? category;

  /// When the stream aired; null when only the position is known.
  final DateTime? airedAt;
}

/// A VOD snapshot of [TwitchService.rememberVod].
class _VodMeta {
  const _VodMeta({
    required this.title,
    required this.login,
    required this.name,
    this.userId,
    this.thumbnailUrl,
    this.avatarUrl,
    this.category,
    this.publishedAt,
    this.duration,
  });

  final String title;
  final String login;
  final String name;
  final String? userId;
  final String? thumbnailUrl;
  final String? avatarUrl;
  final String? category;
  final DateTime? publishedAt;
  final Duration? duration;

  static _VodMeta? of(Map<String, Object?>? j) {
    if (j == null) return null;
    String? str(String k) =>
        j[k] is String && (j[k] as String).isNotEmpty ? j[k] as String : null;
    final published = j['published'];
    final duration = j['duration'];
    return _VodMeta(
      title: str('title') ?? '',
      login: str('login') ?? '',
      name: str('name') ?? '',
      userId: str('user'),
      thumbnailUrl: str('thumb'),
      avatarUrl: str('avatar'),
      category: str('game'),
      publishedAt: published is int
          ? DateTime.fromMillisecondsSinceEpoch(published)
          : null,
      duration: duration is int && duration > 0
          ? Duration(milliseconds: duration)
          : null,
    );
  }

  Map<String, Object?> toJson() => {
    'title': title,
    'login': login,
    'name': name,
    'user': ?userId,
    'thumb': ?thumbnailUrl,
    'avatar': ?avatarUrl,
    'game': ?category,
    'published': ?publishedAt?.millisecondsSinceEpoch,
    'duration': ?duration?.inMilliseconds,
  };
}
