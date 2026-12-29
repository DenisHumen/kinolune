// SPDX-License-Identifier: MPL-2.0
//
// The music queue survives an app restart (MUS-003, ADR-0063): the
// player's snapshot (tracks, order, position, shuffle, repeat, source,
// history) is kept per profile in Preferences as JSON and put back,
// paused, on the next start. Tracks are found again by their library id,
// so a network stream gets its current loopback address and a deleted
// file drops out.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../integration/library.dart';
import '../../integration/player.dart';
import '../../services/preferences.dart';

/// What the music player gets for [t]; [PlayRequest.itemId] lets the queue
/// find the track again after a restart.
PlayRequest musicRequest(MusicTrack t) {
  _coverSeeds[t.id] = t.folder;
  return _musicRequest(t);
}

/// Seeds of the covers drawn for albums without a picture, by track.
final _coverSeeds = <String, String>{};

/// The seed the album of [r] has in the library; of a queue restored before
/// the library is read, the folder of the file, which is the same.
String coverSeedOf(PlayRequest r) =>
    _coverSeeds[r.itemId] ?? folderOfPath(r.uri);

PlayRequest _musicRequest(MusicTrack t) => PlayRequest(
  uri: t.item.playbackUri,
  itemId: t.id,
  title: t.title,
  artist: t.artist,
  album: t.item.album,
  albumId: t.albumId,
  // The Cover Art Archive one (META-021) where the file has none.
  artworkLater: () => t.item.posterUrl ?? t.coverUrl,
  durationMs: t.item.durationMs,
  // MUS-005: the Now Playing format line («FLAC · 24/96»).
  audioFormat: t.codec == null
      ? null
      : AudioFormat(
          codec: t.codec,
          sampleRateHz: t.sampleRateHz,
          bitDepth: t.bitDepth,
          lossless: t.isLossless,
          bitrateKbps: t.bitrateKbps,
        ),
);

/// Keeps the queue of [player] for the active profile.
class MusicQueueStore {
  MusicQueueStore({
    required this.player,
    required this.preferences,
    required this.profileId,
    required this.libraryTracks,
    this.trackNow,
    this.positionEvery = const Duration(seconds: 15),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _untouched = player.queue.revision;

  final MusicPlayerController player;
  final Preferences preferences;

  /// `syncId` of the active profile; null without profiles.
  final Future<String?> Function() profileId;

  /// Present library tracks by id; null when they cannot be read (the
  /// queue is then restored as saved).
  final Future<Map<String, PlayRequest>?> Function() libraryTracks;

  /// The id the library lists the track of an old id by now: the same file
  /// may be listed by another way, with another id (LIB-034). Null when it is
  /// gone.
  final Future<String?> Function(String id)? trackNow;

  /// The playhead of a playing track is saved this often.
  final Duration positionEvery;
  final DateTime Function() _clock;

  /// The queue nobody has touched yet: a restored one may take its place.
  int _untouched;

  String? _key;
  int _savedRevision = -1;
  bool _savedPlaying = false;
  DateTime? _savedAt;
  Future<void>? _inFlight;
  bool _dirty = false;
  bool _listening = false;
  Future<void>? _loading;

  /// Completes when the queue of the active profile is restored.
  Future<void> get ready => _loading ?? Future.value();

  Future<String> _keyFor() async {
    String? id;
    try {
      id = await profileId();
    } catch (e) {
      debugPrint('Music queue: no active profile: $e');
    }
    return Preferences.musicQueue(id ?? 'default');
  }

  /// Restores the saved queue of the active profile (paused) and starts
  /// saving changes.
  Future<void> load() => _loading = _load();

  /// The key whose saved queue is being read: until it is in the player, an
  /// empty player says nothing about it and is not saved over it.
  String? _restoring;

  /// UI-076: Home is there before the saved queue is read, and the user may
  /// have started something: that stays, and is what is kept from now on.
  bool _started() =>
      player.hasQueue &&
      (player.playing || player.queue.revision != _untouched);

  Future<void> _load() async {
    final key = await _keyFor();
    _key = _restoring = key;
    try {
      await _restore(key);
    } finally {
      if (_key == key) _restoring = null;
    }
  }

  Future<void> _restore(String key) async {
    if (!_listening) {
      _listening = true;
      player.addListener(_onChange);
    }
    final raw = await preferences.read(key);
    if (_key != key) return;
    if (_started()) return save();
    if (raw == null || raw.isEmpty) {
      _untouched = player.queue.revision;
      _markSaved();
      return;
    }
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, Object?>) return;
      Map<String, PlayRequest>? tracks;
      try {
        tracks = await libraryTracks();
      } catch (e) {
        debugPrint('Music queue: library tracks not read: $e');
      }
      final now = tracks == null || tracks.isEmpty
          ? const <String, PlayRequest>{}
          : await _elsewhere(json, tracks);
      // A key switch while the library was read: that profile wins.
      if (_key != key) return;
      if (_started()) return await save();
      await player.restore(
        json,
        // No tracks yet (a library still loading): keep the queue as saved.
        resolve: tracks == null || tracks.isEmpty
            ? null
            : (r) {
                final id = r.itemId;
                if (id == null) return r;
                return tracks![id] ?? now[id];
              },
      );
    } catch (e) {
      debugPrint('Music queue: saved queue not restored: $e');
    }
    _untouched = player.queue.revision;
    _markSaved();
  }

  /// Tracks of the saved queue [json] that [tracks] has by another id, by
  /// the saved one (LIB-034): the only song with the same title, artist,
  /// album and length, else the one the library lists for the old id. It
  /// asks the library one song at a time, so the tags go first: a queue may
  /// be thousands long, and an id is unknown once its source is removed.
  Future<Map<String, PlayRequest>> _elsewhere(
    Map<String, Object?> json,
    Map<String, PlayRequest> tracks,
  ) async {
    final out = <String, PlayRequest>{};
    Map<String, PlayRequest?>? byTags;
    for (final list in [json['tracks'], json['recent']]) {
      if (list is! List) continue;
      for (final saved in list) {
        final r = musicRequestFromJson(saved);
        final id = r?.itemId;
        if (r == null || id == null) continue;
        if (tracks.containsKey(id) || out.containsKey(id)) continue;
        if (byTags == null) {
          byTags = {};
          for (final t in tracks.values) {
            // Two songs that look the same: neither is taken.
            byTags.update(_tagsOf(t), (_) => null, ifAbsent: () => t);
          }
        }
        var found = r.durationMs == null ? null : byTags[_tagsOf(r)];
        if (found == null) {
          try {
            found = tracks[await trackNow?.call(id)];
          } catch (e) {
            debugPrint('Music queue: track $id not looked up: $e');
          }
        }
        if (found != null) out[id] = found;
      }
    }
    return out;
  }

  static String _tagsOf(PlayRequest r) =>
      jsonEncode([r.title, r.artist, r.album, r.durationMs]);

  void _markSaved() {
    _savedRevision = player.queue.revision;
    _savedPlaying = player.playing;
    _savedAt = _clock();
  }

  void _onChange() {
    if (_key == null) return;
    final rev = player.queue.revision;
    final playing = player.playing;
    if (rev != _savedRevision || playing != _savedPlaying) {
      unawaited(save());
      return;
    }
    final at = _savedAt;
    if (playing && (at == null || _clock().difference(at) >= positionEvery)) {
      unawaited(save());
    }
  }

  /// Writes the queue now (also when the app goes to the background).
  /// Saves do not overlap: one asked for during a write runs right after
  /// it, with the state of then.
  Future<void> save() {
    final running = _inFlight;
    if (running != null) {
      _dirty = true;
      return running;
    }
    return _inFlight = _saveLoop().whenComplete(() => _inFlight = null);
  }

  Future<void> _saveLoop() async {
    do {
      _dirty = false;
      final key = _key;
      if (key == null || (_restoring == key && !_started())) return;
      _markSaved();
      final value = player.hasQueue ? jsonEncode(player.snapshot()) : null;
      await preferences.write(key, value);
    } while (_dirty);
  }

  /// Another profile became active: keeps the old queue, stops the
  /// music and restores the queue of the new profile.
  Future<void> switchProfile() async {
    await save();
    _key = null;
    await player.stop();
    _untouched = player.queue.revision;
    await load();
  }

  void dispose() {
    if (_listening) player.removeListener(_onChange);
    _listening = false;
  }
}

/// Present tracks of [library] by id as the player gets them.
Future<Map<String, PlayRequest>?> libraryTrackRequests(Library library) async {
  final tracks = await libraryMusic(library).musicTracks().first;
  return {for (final t in tracks) t.id: musicRequest(t)};
}
