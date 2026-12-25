// SPDX-License-Identifier: MPL-2.0
//
// Films and shows of the library for Siri, Shortcuts and Spotlight on an
// iPhone, iPad and Mac (UI-077, ADR-NNNN), on the channel
// `app.kinolune/system_index` (darwin/SystemIndex/SystemIndexBridge.swift).
// Siri asks for a title while the app does not run, so the native side keeps
// a small catalog of its own; this class keeps the catalog in step with the
// library: only what changed goes over, in small batches, and nothing while a
// film plays.
//
// The system shows the catalog to anybody. With App Lock, Search Lock, a PIN
// on the active profile, a kid or a restricted profile there is none: it goes
// away at once, also at a profile switch. It holds titles, years, the kind and
// small posters; no paths, no addresses, no progress. Personal libraries are
// not in the lists it is made of.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../integration/library.dart';
import '../integration/player.dart' show PlayerScreen;
import '../screens/home_feed.dart';
import '../services/app_services.dart';
import '../widgets/artwork_image.dart';
import 'continue_widget.dart' show ContinueCard;

/// What the system shows of a title.
typedef _Text = ({String title, String? original, int? year, bool show});

/// A film or a show for the system.
@immutable
class IndexTitle {
  const IndexTitle._(this.id, this._text, this.artUrl, this.art, this._added);

  factory IndexTitle.of(LibraryItem item) {
    final original = item.originalTitle;
    final url = item.posterUrl;
    return IndexTitle._(
      item.id,
      (
        title: item.title,
        original: original == item.title ? null : original,
        year: item.year,
        show: item.kind == ItemKind.show,
      ),
      url,
      // The same name as on the widget: it survives a restart.
      ContinueCard(
        id: item.id,
        title: item.title,
        artSeed: item.id,
        artUrl: url,
      ).poster,
      item.addedAt?.millisecondsSinceEpoch ?? 0,
    );
  }

  final String id;
  final _Text _text;
  final String? artUrl;

  /// Names the picture [artUrl]; null without one.
  final String? art;
  final int _added;

  Map<String, Object?> toMap() => {
    'id': id,
    'title': _text.title,
    'original': _text.original,
    'year': _text.year,
    'show': _text.show,
    'art': art,
  };
}

/// Keeps the catalog of the system. One per app.
class SystemIndex {
  SystemIndex(
    this.services, {
    this.channel = const MethodChannel('app.kinolune/system_index'),
    bool? supported,
    Future<Object?> Function(String url, {required bool fetch})? poster,
    this.delay = const Duration(seconds: 3),
    this.pause = const Duration(seconds: 30),
    this.retry = const Duration(seconds: 30),
  }) : _poster = poster ?? posterOf,
       supported =
           supported ?? (!kIsWeb && (Platform.isIOS || Platform.isMacOS));

  /// Titles of one message.
  static const batch = 100;

  /// Titles Siri knows by name in «Play …»: the system takes 1000 phrases
  /// for the whole app, in all of its languages.
  static const suggestions = 100;

  /// Posters of one message, and those fetched over the network in one run of
  /// the app. The rest come later, or with the screens that show them.
  static const posterBatch = 20, posterFetches = 200;

  /// Bytes of the pictures in one message, not counting the last one: art of
  /// a network source comes in full size.
  static const posterBytes = 4 * 1024 * 1024;

  /// Titles looked at before the screen gets its turn: the look at the
  /// picture cache is synchronous.
  static const looks = 25;

  /// Physical width of a poster: the system shows it small.
  static const posterWidth = 180;

  final AppServices services;
  final MethodChannel channel;
  final bool supported;

  /// From a change to a look at the library, and the least time between two.
  final Duration delay, pause;

  /// After a catalog that could not be taken away.
  final Duration retry;
  final Future<Object?> Function(String url, {required bool fetch}) _poster;

  bool _on = false;
  StreamSubscription<Object?>? _row;

  /// Posters next to the films are found later (UI-076).
  StreamSubscription<Object?>? _pictures;
  int? _profile;

  /// Grows whenever the work under way must not go on.
  int _turn = 0;
  bool _running = false;
  bool _again = false;
  Timer? _timer;
  Timer? _retryTimer;
  final _sinceRead = Stopwatch();

  /// What the native side has: the text, and the picture it took. Null until
  /// it is asked.
  Map<String, (_Text, String?)>? _have;

  /// The titles started last, newest first.
  List<String> _started = const [];
  List<String>? _suggested;

  /// Whether the native side may hold something (at first: what an earlier
  /// run left).
  bool _dirty = true;
  int _fetched = 0;
  final _noArt = <String>{};

  Future<void> start() async {
    if (!supported) return;
    try {
      _on = await channel.invokeMethod<bool>('supported') ?? false;
    } on MissingPluginException {
      return;
    } on PlatformException catch (e) {
      debugPrint('System index: $e');
      return;
    }
    if (!_on) return;
    services.profileControl.addListener(_onChange);
    services.addListener(_onChange);
    PlayerScreen.anyOpen.addListener(_schedule);
    _onChange();
  }

  /// Stops the work. The catalog stays: Siri and Spotlight use it while the
  /// app does not run.
  void dispose() {
    if (!_on) return;
    _on = false;
    _unfollow();
    _retryTimer?.cancel();
    services.profileControl.removeListener(_onChange);
    services.removeListener(_onChange);
    PlayerScreen.anyOpen.removeListener(_schedule);
  }

  /// The titles may not leave the app, or whose they are is not known.
  bool get _hidden {
    final p = services.profileControl;
    if (!p.available) return false;
    final active = p.active;
    return active == null ||
        active.hasPin ||
        p.appLock ||
        p.locked ||
        p.searchLock ||
        p.restricted ||
        p.justWatchActive;
  }

  void _onChange() {
    if (!_on || !services.loaded) return;
    final profile = services.profileControl.active?.id;
    final following = _row != null;
    if (_hidden || (following && profile != _profile)) {
      _unfollow();
      _clear();
    }
    if (_hidden || _row != null) return;
    _retryTimer?.cancel();
    _profile = profile;
    // The row comes again at every change of the library, and says what was
    // started last.
    _row = HomeFeed(services.library, hidden: services.continueHidden)
        .continueRow()
        .listen((row) {
          _started = [
            for (final e in row)
              if (e.item case final item?) e.show?.id ?? item.id,
          ];
          _schedule();
        }, onError: (Object e) => debugPrint('System index: $e'));
    if (services.library case final LibraryLocalPictures l) {
      _pictures = l.picturesFound.listen((_) => _schedule());
    }
  }

  void _unfollow() {
    _turn++;
    _timer?.cancel();
    unawaited(_row?.cancel());
    _row = null;
    unawaited(_pictures?.cancel());
    _pictures = null;
    _have = null;
    _suggested = null;
    _started = const [];
    _again = false;
    _sinceRead
      ..stop()
      ..reset();
  }

  void _clear() {
    _retryTimer?.cancel();
    if (!_dirty) return;
    _dirty = false;
    unawaited(_sendClear());
  }

  Future<void> _sendClear() async {
    try {
      await channel.invokeMethod<void>('clear');
    } on MissingPluginException {
      return;
    } on PlatformException catch (e) {
      debugPrint('System index: not cleared: $e');
      _dirty = true;
      if (_on && _row == null) _retryTimer = Timer(retry, _clear);
    }
  }

  void _schedule() {
    if (!_on || _row == null || PlayerScreen.anyOpen.value) return;
    if (_running) {
      _again = true;
      return;
    }
    if (_timer?.isActive ?? false) return;
    final rest = _sinceRead.isRunning
        ? pause - _sinceRead.elapsed
        : Duration.zero;
    _timer = Timer(rest > delay ? rest : delay, () => unawaited(_run()));
  }

  Future<void> _run() async {
    _running = true;
    _again = false;
    final turn = _turn;
    try {
      await _sync(turn);
    } catch (e) {
      debugPrint('System index: $e');
      // What was taken is not known: ask at the next change.
      if (turn == _turn) _have = null;
    } finally {
      _running = false;
    }
    if (_again) _schedule();
  }

  /// False: a lock, another profile, or a film has started; [_schedule] comes
  /// back when it may.
  bool _goesOn(int turn) => _on && turn == _turn && !PlayerScreen.anyOpen.value;

  Future<void> _sync(int turn) async {
    final library = services.library;
    final films = await library.movies().first;
    if (!_goesOn(turn)) return;
    final shows = await library.shows().first;
    if (!_goesOn(turn)) return;
    _sinceRead
      ..reset()
      ..start();
    final want = {
      for (final i in films.followedBy(shows)) i.id: IndexTitle.of(i),
    };
    final have = _have ?? await _state();
    if (!_goesOn(turn)) return;
    _have = have;

    final gone = [
      for (final id in have.keys)
        if (!want.containsKey(id)) id,
    ];
    final changed = [
      for (final t in want.values)
        if (have[t.id] case final h
            when h == null ||
                h.$1 != t._text ||
                (h.$2 != null && t.art == null))
          t,
    ];
    while (gone.isNotEmpty || changed.isNotEmpty) {
      final remove = _take(gone, batch);
      final items = _take(changed, batch);
      await _update({
        'remove': remove,
        'items': [for (final t in items) t.toMap()],
      });
      if (turn != _turn) return;
      remove.forEach(have.remove);
      for (final t in items) {
        final art = have[t.id]?.$2;
        have[t.id] = (t._text, art == t.art ? art : null);
      }
      if (!_goesOn(turn)) return;
    }

    final suggested = _suggestions(want);
    if (!listEquals(suggested, _suggested)) {
      await _update({'suggested': suggested});
      if (turn != _turn) return;
      _suggested = suggested;
      if (!_goesOn(turn)) return;
    }
    await _posters(turn, want.values, have);
  }

  /// What was started last, then what came last.
  List<String> _suggestions(Map<String, IndexTitle> want) {
    final newest = want.values.toList()
      ..sort((a, b) {
        final byDate = b._added.compareTo(a._added);
        return byDate != 0 ? byDate : a.id.compareTo(b.id);
      });
    return {
      ..._started.where(want.containsKey),
      for (final t in newest) t.id,
    }.take(suggestions).toList();
  }

  Future<void> _posters(
    int turn,
    Iterable<IndexTitle> titles,
    Map<String, (_Text, String?)> have,
  ) async {
    final ready = <(IndexTitle, Object)>[];
    var misses = 0, looked = 0, bytes = 0;

    Future<bool> send() async {
      if (ready.isEmpty) return true;
      final sent = List.of(ready);
      ready.clear();
      bytes = 0;
      final taken = await _update({
        'items': [
          for (final (t, picture) in sent) {...t.toMap(), 'poster': picture},
        ],
      });
      if (turn != _turn) return false;
      for (final (t, _) in sent) {
        final ok = taken.contains(t.id);
        have[t.id] = (t._text, ok ? t.art : null);
        // Not a picture: the same one again would not help.
        if (!ok) _noArt.add(t.art!);
      }
      return _goesOn(turn);
    }

    for (final t in titles) {
      final (url, art) = (t.artUrl, t.art);
      if (url == null || art == null || have[t.id]?.$2 == art) continue;
      if (_noArt.contains(art)) continue;
      if (++looked % looks == 0) {
        await Future<void>.delayed(Duration.zero);
        if (!_goesOn(turn)) return;
      }
      var picture = await _poster(url, fetch: false);
      // Five in a row did not come: no network.
      if (picture == null && _fetched < posterFetches && misses < 5) {
        _fetched++;
        picture = await _poster(url, fetch: true);
        misses = picture == null ? misses + 1 : 0;
        if (picture == null) _noArt.add(art);
      }
      if (!_goesOn(turn)) return;
      if (picture == null) continue;
      ready.add((t, picture));
      if (picture is Uint8List) bytes += picture.length;
      final full = ready.length >= posterBatch || bytes >= posterBytes;
      if (full && !await send()) return;
    }
    await send();
  }

  static List<T> _take<T>(List<T> from, int count) {
    final n = math.min(count, from.length);
    final out = from.sublist(0, n);
    from.removeRange(0, n);
    return out;
  }

  Future<Map<String, (_Text, String?)>> _state() async {
    final rows = await channel.invokeListMethod<Map<Object?, Object?>>('state');
    return {
      for (final r in rows ?? const <Map<Object?, Object?>>[])
        if (r case {
          'id': final String id,
          'title': final String title,
          'show': final bool show,
        })
          id: (
            (
              title: title,
              original: r['original'] as String?,
              year: r['year'] as int?,
              show: show,
            ),
            r['art'] as String?,
          ),
    };
  }

  /// Sends a change; answers with the titles whose picture was taken.
  Future<Set<String>> _update(Map<String, Object?> change) async {
    _dirty = true;
    final taken = await channel.invokeListMethod<String>('update', change);
    return {...?taken};
  }

  /// The picture at [url] for the native side to make small: a path, or the
  /// bytes. Without [fetch] only what is on this device already.
  static Future<Object?> posterOf(String url, {required bool fetch}) async {
    if (url.startsWith('file://')) return Uri.parse(url).toFilePath();
    if (!url.startsWith('http://') && !url.startsWith('https://')) return null;
    // Art of a network source through the core's own proxy: not in the cache.
    if (isLoopbackUrl(url)) return fetch ? _read(Uri.parse(url)) : null;
    final cache = appArtworkCache;
    return fetch
        ? await cache?.resolve(url, width: posterWidth)
        : cache?.cached(url, width: posterWidth);
  }

  static Future<Uint8List?> _read(Uri url) async {
    const limit = 8 * 1024 * 1024;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final response = await (await client.getUrl(url)).close();
      if (response.statusCode != HttpStatus.ok) return null;
      final out = BytesBuilder(copy: false);
      await for (final part in response.timeout(const Duration(seconds: 20))) {
        out.add(part);
        if (out.length > limit) return null;
      }
      return out.takeBytes();
    } on Exception {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
