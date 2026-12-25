// SPDX-License-Identifier: MPL-2.0
//
// The history of the Twitch chat (TWI-053, ADR «chat history»): the user's
// own conversations, kept until the user deletes them, and everything that
// was on the screen during the last day. The core records and searches;
// this is what the app needs of it, so that widgets run on a fake.

import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:pa_core/pa_core.dart';
import 'package:path_provider/path_provider.dart';

/// The history of the active profile. Every call may throw: the history
/// never gets in the way of the chat.
abstract class TwitchHistory {
  /// Makes [revision] tell the truth; every other call does it too.
  Future<void> open();

  /// Changes with every change of the conversations, also by another
  /// device; cheap to ask.
  int get revision;

  Future<List<CoreHistoryPerson>> people(String query, {int limit = 50});

  /// Somebody by the Twitch id (may be empty) or login; null: no
  /// conversation.
  Future<CoreHistoryPerson?> person({String userId = '', String login = ''});

  /// A page of a conversation, the newest first.
  Future<List<CoreHistoryLine>> talk(int person, {int? before, int limit = 60});

  /// Conversations with all words of [query], the newest first; [person]:
  /// only the conversation with them.
  Future<List<CoreHistoryLine>> search(
    String query, {
    int? person,
    int? before,
    int limit = 60,
  });

  /// The same in the chat of the last day.
  Future<List<CoreHistoryLine>> searchRecent(
    String query, {
    int? before,
    int limit = 60,
  });

  /// The file of an emote; null: show its text.
  Future<CoreChatImage?> image(String key);

  /// Deletes for good, also from the copies of the library and, when the
  /// conversations are synced, on the other devices and in the cloud. An
  /// account goes from every profile, anything else from [profile] (its
  /// syncId), whichever is active by now; empty: from the active one.
  Future<void> forget(
    CoreForgetScope scope, {
    String id = '',
    String login = '',
    String profile = '',
  });

  /// Lines of conversations of a Twitch account in all profiles.
  Future<int> accountLines(String id);

  /// Settings, sizes and sync. Counts all lines: not for every frame.
  Future<CoreHistoryStatus> status();
  Future<void> setKeep(bool keep);
  Future<void> setSync(bool sync);
  Future<void> setRecentMb(int mb);

  /// The core object a chat records into; null: this history records
  /// nothing (demo, tests).
  Future<CoreChatHistory?> recorder();

  void dispose();
}

/// [TwitchHistory] over the Rust core. Opened on first use.
class CoreTwitchHistory implements TwitchHistory {
  CoreTwitchHistory(this._library, {required this.smallDevice});

  final CoreLibrary _library;

  /// A phone or a TV: less room for the chat of the last day.
  final bool smallDevice;

  CoreChatHistory? _core;
  Future<CoreChatHistory>? _opening;

  Future<CoreChatHistory> _open() => _opening ??= () async {
    try {
      final cache = await getApplicationCacheDirectory();
      return _core = CoreChatHistory.open(
        library_: _library,
        smallDevice: smallDevice,
        // The history shows still emotes: a page of old lines is for
        // reading.
        options: CoreChatOptions(
          cacheDir: cache.path,
          devicePixelRatio:
              PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1,
          dark: true,
          animate: false,
          flushMs: 0,
          thirdPartyEmotes: true,
        ),
      );
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }();

  @override
  Future<CoreChatHistory?> recorder() async {
    try {
      return await _open();
    } catch (e) {
      debugPrint('Twitch chat history not opened: $e');
      return null;
    }
  }

  @override
  Future<void> open() => _open();

  @override
  int get revision => _core?.revision() ?? 0;

  @override
  Future<List<CoreHistoryPerson>> people(
    String query, {
    int limit = 50,
  }) async => (await _open()).people(query: query, limit: limit);

  @override
  Future<CoreHistoryPerson?> person({
    String userId = '',
    String login = '',
  }) async => (await _open()).person(userId: userId, login: login);

  @override
  Future<List<CoreHistoryLine>> talk(
    int person, {
    int? before,
    int limit = 60,
  }) async =>
      (await _open()).talk(person: person, before: before, limit: limit);

  @override
  Future<List<CoreHistoryLine>> search(
    String query, {
    int? person,
    int? before,
    int limit = 60,
  }) async => (await _open()).search(
    query: query,
    filter: CoreHistoryFilter(person: person, before: before),
    limit: limit,
  );

  @override
  Future<List<CoreHistoryLine>> searchRecent(
    String query, {
    int? before,
    int limit = 60,
  }) async => (await _open()).searchRecent(
    query: query,
    filter: CoreHistoryFilter(before: before),
    limit: limit,
  );

  @override
  Future<CoreChatImage?> image(String key) async =>
      (await _open()).image(key: key);

  @override
  Future<void> forget(
    CoreForgetScope scope, {
    String id = '',
    String login = '',
    String profile = '',
  }) async => (await _open()).forget(
    scope: scope,
    id: id,
    login: login,
    forever: false,
    profile: profile.isEmpty ? null : profile,
  );

  @override
  Future<int> accountLines(String id) async =>
      (await _open()).accountLines(id: id);

  @override
  Future<CoreHistoryStatus> status() async => (await _open()).status();

  @override
  Future<void> setKeep(bool keep) async => (await _open()).setKeep(keep: keep);

  @override
  Future<void> setSync(bool sync) async => (await _open()).setSync(sync_: sync);

  @override
  Future<void> setRecentMb(int mb) async => (await _open()).setRecentMb(mb: mb);

  @override
  void dispose() {
    // A chat may still record into it: the core frees it with the last one.
    _core?.dispose();
    _core = null;
  }
}
