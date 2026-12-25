// SPDX-License-Identifier: MPL-2.0
//
// CarPlay on an iPhone (MUS-014, ADR-NNNN), the Dart side of the channel
// `app.kinolune/carplay` (ios/Runner/CarPlay.swift). The car's screen is
// drawn by the system from lists; the library, the rules of who may see it
// and the player stay here.
//
// The car sees what the app itself would show at this moment: nothing while
// it is locked or waits for a profile. What plays goes on, as on the lock
// screen.
//
// iOS may start the app from the car without a window, so nothing here
// needs one: no BuildContext and no drawing (covers go as a file or as
// bytes, and the native side makes them small).

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../features/music/carplay_pages.dart';
import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../profiles/profile_controller.dart';
import '../screens/music/music_play.dart';
import '../services/app_services.dart';
import '../widgets/artwork.dart' show kDemoArtScheme;
import '../widgets/artwork_image.dart';

/// Whether the car may show the library now.
enum CarPlayGate {
  open,

  /// The app is still starting.
  loading,

  /// App Lock.
  locked,

  /// The app would ask who is watching, or for this profile's PIN.
  profile,

  /// This profile has no music («just watch», or none in its folders).
  noMusic;

  static CarPlayGate of(AppServices services) {
    if (!services.loaded) return loading;
    final p = services.profileControl;
    if (p.locked) return locked;
    final active = p.active;
    if (p.available && active == null) return profile;
    // A start from the car never shows the picker, so with it on only a
    // profile that anybody may enter there opens here.
    if (p.pickerPending &&
        active != null &&
        ProfileController.asksOwnPin(active)) {
      return profile;
    }
    if (p.justWatchActive || p.musicHidden) return noMusic;
    return open;
  }
}

/// Serves the car. One per run of the app.
class CarPlay {
  CarPlay(
    this._services, {
    this.channel = const MethodChannel(channelName),
    this.delay = const Duration(seconds: 1),
    SystemMediaSession? session,
  }) : _sessionOverride = session;

  static const channelName = 'app.kinolune/carplay';

  /// The one of the running app; null where there is no CarPlay.
  static CarPlay? current;

  final MethodChannel channel;

  /// Changes of the library within this time make one message.
  final Duration delay;
  final SystemMediaSession? _sessionOverride;

  AppServices _services;
  _Library? _library;
  bool _connected = false;
  Timer? _timer;
  (CarPlayGate, int?)? _state;
  Map<String, Object?>? _playing;
  bool _favoritesTab = false;

  /// Starts to answer the car, now or when it connects.
  Future<void> start() async {
    channel.setMethodCallHandler(_onCall);
    _follow();
    await _send('ready');
  }

  /// The app goes on with other services (the demo library).
  void use(AppServices services) {
    _leave();
    _services = services;
    _follow();
    if (_connected) _send('changed', {'reset': true}).ignore();
  }

  void dispose() {
    _leave();
    channel.setMethodCallHandler(null);
    if (identical(current, this)) current = null;
  }

  void _follow() {
    _state = _now;
    _services.addListener(_onState);
    _services.profileControl.addListener(_onState);
    _services.locale.addListener(_schedule);
    _services.smartPlaylists.playlists.addListener(_schedule);
    _services.music.addListener(_onMusic);
  }

  void _leave() {
    _services.removeListener(_onState);
    _services.profileControl.removeListener(_onState);
    _services.locale.removeListener(_schedule);
    _services.smartPlaylists.playlists.removeListener(_schedule);
    _services.music.removeListener(_onMusic);
    _drop();
  }

  /// Nothing of this library is shown from here on.
  void _drop() {
    _timer?.cancel();
    _library?.close();
    _library = null;
  }

  (CarPlayGate, int?) get _now =>
      (CarPlayGate.of(_services), _services.profileControl.active?.id);

  AppLocalizations get _l10n => lookupAppLocalizations(
    _services.locale.value ?? _services.systemLocale(),
  );

  // -- to the car -------------------------------------------------------------

  void _onState() {
    final now = _now;
    if (now == _state) return;
    _state = now;
    // Another profile or a lock: the old lists go at once.
    _drop();
    if (_connected) _send('changed', {'reset': true}).ignore();
  }

  void _schedule() {
    if (!_connected || (_timer?.isActive ?? false)) return;
    _timer = Timer(delay, () => _send('changed', {'reset': false}).ignore());
  }

  void _onMusic() {
    if (!_connected) return;
    final m = _services.music;
    final now = <String, Object?>{
      'track': m.current?.itemId,
      'playing': m.playing,
      'shuffle': m.shuffle,
      'repeat': m.repeat.name,
    };
    if (mapEquals(now, _playing)) return;
    _playing = now;
    _send('playing', now).ignore();
  }

  Future<void> _send(String method, [Object? args]) async {
    try {
      await channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Not an iPhone, or a test.
    } on PlatformException catch (e) {
      debugPrint('CarPlay: $method: $e');
    }
  }

  // -- from the car -----------------------------------------------------------

  Future<Object?> _onCall(MethodCall call) async {
    final args =
        (call.arguments as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    final limit = args['items'] as int? ?? 0;
    switch (call.method) {
      case 'root':
        _connected = true;
        final tabs = args['tabs'] as int? ?? 0;
        _favoritesTab = tabs >= 5;
        _playing = null;
        final pages = await _pages();
        _onMusic();
        return pages == null
            ? {'message': _message()}
            : {
                'tabs': [
                  for (final p in pages.root(tabs: tabs, limit: limit))
                    p.toMap(),
                ],
              };
      case 'page':
        final pages = await _pages();
        final page = await pages?.page(
          args['id']! as String,
          limit: limit,
          favoritesTab: _favoritesTab,
        );
        return _open ? page?.toMap() : null;
      case 'play':
        return _play(args['page']! as String, args['item']! as String);
      case 'shuffle':
        await _services.music.toggleShuffle();
      case 'repeat':
        await _services.music.cycleRepeat();
      case 'cover':
        return _open
            ? carPlayCover(args['art']! as String, width: args['width']! as int)
            : null;
      case 'disconnect':
        _connected = false;
        _drop();
    }
    return null;
  }

  bool get _open => CarPlayGate.of(_services) == CarPlayGate.open;

  /// Null while there is nothing to say: the car shows that it loads.
  String? _message() => switch (CarPlayGate.of(_services)) {
    CarPlayGate.open || CarPlayGate.loading => null,
    CarPlayGate.locked => _l10n.carplayUnlock,
    CarPlayGate.profile => _l10n.carplayChooseProfile,
    CarPlayGate.noMusic => _l10n.carplayNoMusic,
  };

  /// The library as it is now; null while the car may not see it.
  Future<CarPlayPages?> _pages() async {
    while (true) {
      // A profile switch is told only when all of it is done, but the lists
      // of the old one must not go out from its first moment.
      _onState();
      if (!_connected || !_open) return null;
      final library = _library ??= _Library(_services.library, _schedule);
      await library.ready;
      _onState();
      // A lock or another profile came meanwhile: this one is closed.
      if (!identical(library, _library)) continue;
      return CarPlayPages(
        l10n: _l10n,
        index: library.index,
        favoriteIds: library.favorites,
        playlists: library.playlists,
        smartPlaylists: _services.smartPlaylists.playlists.value,
        playlistItems: library.music.musicPlaylistItems,
      );
    }
  }

  /// Starts to play; true when the car may show Now Playing.
  Future<bool> _play(String page, String item) async {
    final pages = await _pages();
    final q = await pages?.queue(page, item);
    if (q == null || !_open) return false;
    // A video on the phone gives way, as it does to a call.
    final session = _sessionOverride ?? SystemMediaSession.instance;
    if (!_services.music.playing && (session.active?.info?.playing ?? false)) {
      session.send(MediaSessionCommand.pause);
    }
    // Opening a file of a network share takes a while; the car does not wait.
    playTracks(
      _services,
      q.tracks,
      index: q.index,
      shuffle: q.shuffle,
      source: q.source,
    ).catchError((Object e) => debugPrint('CarPlay: not played: $e')).ignore();
    return true;
  }
}

/// The music of the active profile, followed while the car is connected.
class _Library {
  _Library(Library library, this._changed) : music = libraryMusic(library) {
    final m = music;
    _listen(m.musicTracks(), (List<MusicTrack> v) {
      _tracks = v;
      _index = null;
    });
    _listen(m.musicPlaylists(), (List<MusicPlaylist> v) => playlists = v);
    if (library case final LibraryLists lists) {
      _listen(
        lists.favorites(),
        (List<LibraryItem> v) => favorites = [for (final i in v) i.id],
      );
    }
    if (m case final LibraryMusicMetadata info) {
      _listen(info.musicArtistInfos(), (List<MusicArtistInfo> v) {
        _infos = v;
        _index = null;
      });
    }
  }

  final LibraryMusic music;
  final void Function() _changed;
  final _subs = <StreamSubscription<Object?>>[];
  final _first = <Completer<void>>[];

  List<MusicTrack> _tracks = const [];
  List<MusicArtistInfo> _infos = const [];
  List<MusicPlaylist> playlists = const [];
  List<String> favorites = const [];
  MusicIndex? _index;

  /// Everything was read once.
  late final Future<void> ready = Future.wait([
    for (final c in _first) c.future,
  ]);

  MusicIndex get index => _index ??= MusicIndex([
    for (final t in _tracks)
      if (!t.audiobook) t,
  ], artistInfo: _infos);

  void _listen<T>(Stream<T> stream, void Function(T) take) {
    final first = Completer<void>();
    _first.add(first);
    _subs.add(
      stream.listen(
        (v) {
          take(v);
          if (first.isCompleted) {
            _changed();
          } else {
            first.complete();
          }
        },
        onError: (Object e) {
          debugPrint('CarPlay: the library was not read: $e');
          if (!first.isCompleted) first.complete();
        },
        onDone: () {
          if (!first.isCompleted) first.complete();
        },
      ),
    );
  }

  void close() {
    for (final s in _subs) {
      s.cancel().ignore();
    }
    // Whoever waits looks again and finds this one closed.
    for (final c in _first) {
      if (!c.isCompleted) c.complete();
    }
  }
}

/// The cover [url] for the car: the path of a file on this device or the
/// bytes of a picture, not scaled; null when it cannot be had now.
Future<Object?> carPlayCover(
  String url, {
  required int width,
  ArtworkCache? cache,
}) async {
  try {
    if (url.startsWith(kDemoArtScheme)) return null;
    if (url.startsWith(kAssetArtScheme)) {
      final data = await rootBundle.load(url.substring(kAssetArtScheme.length));
      return Uint8List.sublistView(data);
    }
    // Local art of a network source, through the core's stream proxy.
    if (isLoopbackUrl(url)) return await _fetch(Uri.parse(url));
    if (url.startsWith('http://') || url.startsWith('https://')) {
      final c = cache ?? appArtworkCache;
      return c?.cached(url, width: width) ??
          await c?.resolve(url, width: width);
    }
    return url.startsWith('file://') ? Uri.parse(url).toFilePath() : url;
  } catch (e) {
    debugPrint('CarPlay: no cover: $e');
    return null;
  }
}

/// Larger pictures are not covers.
const _maxCoverBytes = 32 * 1024 * 1024;

Future<Uint8List?> _fetch(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final response = await (await client.getUrl(uri)).close();
    if (response.statusCode != HttpStatus.ok) return null;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 20))) {
      bytes.add(chunk);
      if (bytes.length > _maxCoverBytes) return null;
    }
    return bytes.takeBytes();
  } finally {
    client.close(force: true);
  }
}
