// SPDX-License-Identifier: MPL-2.0
//
// PLAY-020: the discs that are in a drive right now, of this computer and of
// the user's servers, as one list. A disc is not a title of the library: it
// is here while it is in the drive, and only its position is remembered, for
// the next time it is put in.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../integration/library.dart';
import '../services/preferences.dart';
import 'disc_film.dart';

/// `MY_HOLIDAY_2024` → «My holiday 2024»: names on discs are written in
/// capitals with underscores. A name somebody wrote with care stays as it is.
String discName(String volume) {
  final words = volume.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ');
  final name = words.trim();
  if (name.isEmpty || name != name.toUpperCase()) return name;
  return name[0] + name.substring(1).toLowerCase();
}

class DriveDiscs extends ChangeNotifier {
  DriveDiscs({
    required this.library,
    required this.preferences,
    this.hasDrives = false,
    this.lookup,
  });

  final Library library;
  final Preferences preferences;

  /// This device may have a drive: a computer.
  final bool hasDrives;

  /// Finds the film of a disc; null: nobody is asked.
  final DiscLookup? lookup;

  /// The banner waits no longer for its name.
  static const lookupTime = Duration(seconds: 3);

  final _films = <String, DiscFilm>{};

  /// The film on [disc], when it is known for certain.
  DiscFilm? filmOf(DriveDisc disc) => _films[disc.id];

  /// The answer is kept: the same disc has its name at once, also offline.
  Future<void> _learn(DriveDisc disc) async {
    final ask = lookup;
    if (ask == null || _films.containsKey(disc.id) || !asksForFilm(disc)) {
      return;
    }
    final asked = discQuestion(disc.name);
    if (asked == null) return;
    try {
      final key = Preferences.discFilm(disc.id);
      var film = DiscFilm.decode(await preferences.read(key) ?? '');
      if (film == null) {
        film = theFilm(asked, await ask(asked.title, asked.year));
        if (film == null) return;
        await preferences.write(key, film.encode());
      }
      _films[disc.id] = film;
      if (!_disposed && isIn(disc.id)) notifyListeners();
    } catch (e) {
      // No network or no provider: asked again when it is put in again.
      debugPrint('Film of a disc not found: $e');
    }
  }

  LibraryDriveDiscs? get _source => switch (library) {
    final LibraryDriveDiscs l => l,
    _ => null,
  };

  /// By the source of the server; this computer is null.
  final _discs = <String?, List<DriveDisc>>{};
  final _places = <String, Progress>{};
  final _subs = <StreamSubscription<void>>[];

  /// The questions to one server: only the last answer counts.
  final _asked = <String, int>{};
  final _found = StreamController<DriveDisc>.broadcast(sync: true);
  final _gone = StreamController<DriveDisc>.broadcast(sync: true);
  bool _disposed = false;

  /// A disc to tell about: once while it is in, however often the app starts.
  Stream<DriveDisc> get found => _found.stream;

  /// A disc that was taken out.
  Stream<DriveDisc> get gone => _gone.stream;

  /// What is in the drives, this computer first. A server on this computer
  /// sees the same drive: its disc is listed once.
  List<DriveDisc> get discs {
    final seen = <String>{};
    return [
      for (final d in [
        ...?_discs[null],
        for (final MapEntry(:key, :value) in _discs.entries)
          if (key != null) ...value,
      ])
        if (seen.add(d.id)) d,
    ];
  }

  bool isIn(String id) => _discs.values.any((l) => l.any((d) => d.id == id));

  /// Where the viewer stopped on [disc]; 0: from the start, or there are
  /// several videos on it and each has its own place ([resumeAt]).
  int resumeMs(DriveDisc disc) => disc.files.length > 1
      ? 0
      : resumePositionMs(_places[_placeOf(disc)]);

  /// Where the viewer stopped at the place [id] ([DriveDisc.placeOf]).
  int resumeAt(String id) => resumePositionMs(_places[id]);

  static String _placeOf(DriveDisc disc) => switch (disc.film) {
    final film? => disc.placeOf(film),
    null => disc.id,
  };

  /// Call it before the library starts to watch its sources: a server says
  /// what is in its drive as soon as the line to it opens.
  void start() {
    final source = _source;
    if (source == null || _subs.isNotEmpty || _disposed) return;
    _subs.add(
      source.serverDiscChanges.listen((id) => unawaited(_askServer(id))),
    );
    if (hasDrives) {
      _subs.add(
        source.driveDiscs().listen(
          (discs) => unawaited(_take(null, discs)),
          onError: (Object e) => debugPrint('Drives not followed: $e'),
        ),
      );
    }
  }

  Future<void> _askServer(String id) async {
    final turn = _asked[id] = (_asked[id] ?? 0) + 1;
    try {
      final discs = await _source!.serverDiscs(id);
      if (_asked[id] == turn) await _take(id, discs);
    } catch (e) {
      // The line to the server is opened again by the core, which asks then.
      debugPrint('Discs of a server not read: $e');
    }
  }

  /// Sources that are not there any more take their discs with them.
  void keepSources(Iterable<String> ids) {
    final left = ids.toSet();
    for (final id in _discs.keys.nonNulls.toList()) {
      if (left.contains(id)) continue;
      // An answer on its way is about a server that is not ours any more.
      _asked[id] = (_asked[id] ?? 0) + 1;
      unawaited(_take(id, const []));
    }
  }

  /// The answers of one drive: a disc taken out while its place was read must
  /// not come back.
  final _takes = <String?, int>{};

  Future<void> _take(String? from, List<DriveDisc> now) async {
    if (_disposed) return;
    final take = _takes[from] = (_takes[from] ?? 0) + 1;
    final before = _discs[from] ?? const <DriveDisc>[];
    for (final d in now) {
      if (!before.any((b) => b.id == d.id)) await _readPlace(_placeOf(d));
    }
    if (_disposed || _takes[from] != take) return;
    _discs[from] = now;
    if (before.isNotEmpty || now.isNotEmpty) notifyListeners();
    for (final d in before) {
      if (!isIn(d.id)) _gone.add(d);
    }
    if (now.isNotEmpty) {
      await Future.wait([for (final d in now) _learn(d)])
          .timeout(lookupTime, onTimeout: () => const []);
      if (_disposed || _takes[from] != take) return;
    }
    await _tell(from, now);
  }

  /// Who listens to [found] is there now: what is in the drives already.
  Future<void> tell() async {
    for (final MapEntry(:key, :value) in _discs.entries.toList()) {
      await _tell(key, value);
    }
  }

  /// [found] for the discs not told about yet. What was told is kept until
  /// the drive is seen without the disc.
  Future<void> _tell(String? from, List<DriveDisc> now) async {
    // Nobody to hear it yet: [tell] does it then.
    if (!_found.hasListener) return;
    final key = Preferences.discTold(from ?? 'here');
    final told = (await preferences.read(key))?.split(' ') ?? const [];
    final ids = [for (final d in now) d.id];
    if (!listEquals(told, ids)) {
      await preferences.write(key, ids.isEmpty ? null : ids.join(' '));
    }
    for (final d in now) {
      // Taken out meanwhile, or the same drive seen by a server here.
      if (_disposed || told.contains(d.id) || !isIn(d.id)) continue;
      if (!_told.add(d.id)) continue;
      _found.add(d);
    }
    _told.removeWhere((id) => !isIn(id));
  }

  final _told = <String>{};

  Future<void> _readPlace(String id) async {
    try {
      final p = await _source!.discProgress(id);
      if (p == null) {
        _places.remove(id);
      } else {
        _places[id] = p;
      }
    } catch (e) {
      debugPrint('Place on a disc not read: $e');
    }
  }

  /// The place [id] as it is now, maybe from another device.
  Future<int> freshResumeMs(String id) async {
    await _readPlace(id);
    return resumeAt(id);
  }

  Future<void> savePlace(Progress p) async {
    _places[p.itemId] = p;
    await _source?.saveDiscProgress(p);
  }

  /// The player closed, or another profile is here.
  Future<void> placesChanged() async {
    for (final d in discs) {
      await _readPlace(_placeOf(d));
    }
    if (!_disposed) notifyListeners();
  }

  /// A film of a disc does not fit through a relay.
  Future<bool> throughRelay(DriveDisc disc) async {
    try {
      return await _source!.discThroughRelay(disc);
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_found.close());
    unawaited(_gone.close());
    super.dispose();
  }
}
