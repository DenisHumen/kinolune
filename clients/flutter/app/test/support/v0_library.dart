// SPDX-License-Identifier: MPL-2.0
//
// A library without the core for tests: only the [Library] interface
// (v0), backed by a [FakeLibrary] — no episode stream, no watch marks.

import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';

/// A library without the core: only the [Library] interface (v0).
class V0Library implements Library {
  V0Library(this._f);
  final FakeLibrary _f;

  @override
  Future<List<MediaSource>> sources() => _f.sources();
  @override
  Future<MediaSource> addSource(MediaSource s) => _f.addSource(s);
  @override
  Future<void> removeSource(String id) => _f.removeSource(id);
  @override
  Stream<ScanProgress> scan({String? sourceId}) => _f.scan(sourceId: sourceId);
  @override
  Future<void> setTmdbApiKey(String? key) => _f.setTmdbApiKey(key);
  @override
  Future<String?> tmdbApiKey() => _f.tmdbApiKey();
  @override
  Future<void> setMetadataLanguage(String? language) =>
      _f.setMetadataLanguage(language);
  @override
  Stream<List<LibraryItem>> movies() => _f.movies();
  @override
  Stream<List<LibraryItem>> shows() => _f.shows();
  @override
  Stream<List<LibraryItem>> episodes(String showId) => _f.episodes(showId);
  @override
  Stream<List<LibraryItem>> tracks() => _f.tracks();
  @override
  Stream<List<(LibraryItem, Progress)>> continueWatching() =>
      _f.continueWatching();
  @override
  Stream<List<LibraryItem>> recentlyAdded({
    ItemKind kind = ItemKind.movie,
    int limit = 20,
  }) => _f.recentlyAdded(kind: kind, limit: limit);
  @override
  Future<LibraryItem?> item(String id) => _f.item(id);
  @override
  Future<Progress?> progress(String itemId) => _f.progress(itemId);
  @override
  Future<LibraryItem?> nextEpisode(String itemId) => _f.nextEpisode(itemId);
  @override
  Future<List<LibraryItem>> search(String query, {int limit = 100}) =>
      _f.search(query, limit: limit);
  @override
  Future<List<SearchGroup>> searchGrouped(
    String query, {
    int perGroup = searchPerGroupDefault,
  }) => _f.searchGrouped(query, perGroup: perGroup);
  @override
  Future<void> saveProgress(Progress p) => _f.saveProgress(p);
  @override
  Future<void> fixMatch(
    String itemId, {
    int? tmdbId,
    String? title,
    int? year,
  }) => _f.fixMatch(itemId, tmdbId: tmdbId, title: title, year: year);
  @override
  Future<void> startWatching({
    Duration networkInterval = const Duration(minutes: 15),
    bool scanOnStart = true,
  }) async {}
  @override
  Future<void> stopWatching() async {}
  @override
  Future<void> close() => _f.close();
}
