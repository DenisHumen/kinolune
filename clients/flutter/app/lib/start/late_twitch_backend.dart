// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the Twitch section of the library while it is being opened.

import '../twitch/twitch_backend.dart';
import '../twitch/twitch_models.dart';
import 'late.dart';

class LateTwitchBackend implements TwitchBackend {
  LateTwitchBackend({this.expectSignIn = false});

  /// Whether this build has a Twitch client id: signing in is offered
  /// already.
  final bool expectSignIn;

  final _late = Late<TwitchBackend>();

  /// The opened backend itself; null until [attach].
  TwitchBackend? get opened => _late.value;

  void attach(TwitchBackend backend) => _late.attach(backend);

  /// Favourites only, until [attach] after all.
  void giveUp() => _late.giveUp(const LocalTwitchBackend());

  /// The section could not be opened: whether someone is signed in is not
  /// known, so nothing of theirs may be forgotten.
  bool get givenUp => _late.standIn;

  @override
  bool get canSignIn => _late.value?.canSignIn ?? expectSignIn;

  @override
  TwitchAccount? get account => _late.value?.account;

  @override
  Future<TwitchDeviceLogin> startLogin({
    bool chat = false,
    bool clips = false,
  }) async => (await _late.future).startLogin(chat: chat, clips: clips);

  @override
  bool get canMakeClips => _late.value?.canMakeClips ?? false;

  @override
  Future<TwitchClipResult> makeClip(String broadcasterId) async =>
      (await _late.future).makeClip(broadcasterId);

  @override
  Future<TwitchAccount?> pollLogin() async => (await _late.future).pollLogin();

  @override
  Future<void> signOut() async => (await _late.future).signOut();

  @override
  Future<List<TwitchChannel>> users({
    List<String> ids = const [],
    List<String> logins = const [],
  }) async => (await _late.future).users(ids: ids, logins: logins);

  @override
  Future<List<TwitchStream>> liveStreams(List<String> userIds) async =>
      (await _late.future).liveStreams(userIds);

  @override
  Future<List<TwitchChannel>> followed() async =>
      (await _late.future).followed();

  @override
  Future<List<TwitchVideo>> videos(
    String userId, {
    TwitchVideoType? type,
    int limit = 20,
    TwitchVideoSort sort = TwitchVideoSort.time,
  }) async =>
      (await _late.future).videos(userId, type: type, limit: limit, sort: sort);

  @override
  Future<List<TwitchClip>> clips(
    String userId, {
    int limit = 20,
    DateTime? since,
  }) async => (await _late.future).clips(userId, limit: limit, since: since);

  @override
  Future<int?> followersTotal(String userId) async =>
      (await _late.future).followersTotal(userId);

  @override
  Future<List<TwitchScheduleSegment>> schedule(String userId) async =>
      (await _late.future).schedule(userId);

  @override
  Future<List<TwitchChannel>> searchChannels(String query) async =>
      (await _late.future).searchChannels(query);

  @override
  Future<List<TwitchCategory>> searchCategories(String query) async =>
      (await _late.future).searchCategories(query);

  @override
  Future<TwitchPage<TwitchCategory>> topCategories({
    String? cursor,
    int limit = 40,
  }) async => (await _late.future).topCategories(cursor: cursor, limit: limit);

  @override
  Future<TwitchPage<TwitchStream>> categoryStreams(
    String gameId, {
    String? language,
    String? cursor,
    int limit = 30,
  }) async => (await _late.future).categoryStreams(
    gameId,
    language: language,
    cursor: cursor,
    limit: limit,
  );

  @override
  Future<List<TwitchChannel>> searchCached(String query) async =>
      (await _late.future).searchCached(query);

  @override
  Future<List<TwitchVideo>> cachedVideos(String userId) async =>
      (await _late.future).cachedVideos(userId);

  @override
  Future<List<TwitchChapter>> chapters(String videoId) async =>
      (await _late.future).chapters(videoId);

  @override
  Future<List<TwitchChapter>> vodChapters(
    String videoId, {
    String? login,
  }) async => (await _late.future).vodChapters(videoId, login: login);

  @override
  Future<List<TwitchVideo>> categoryVideos(String gameId) async =>
      (await _late.future).categoryVideos(gameId);

  @override
  Future<List<TwitchProgressEntry>> continueVods() async =>
      (await _late.future).continueVods();

  @override
  Future<void> syncFavorite(TwitchChannel channel, bool favorite) async =>
      (await _late.future).syncFavorite(channel, favorite);

  @override
  Future<void> syncNotify(TwitchChannel channel, bool notify) async =>
      (await _late.future).syncNotify(channel, notify);
}
