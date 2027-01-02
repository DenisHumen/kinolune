// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pa_media_session/pa_media_session.dart' show MprisSession;

/// What plays, as the system media session shows it (PLAY-AND-008).
enum MediaSessionKind { music, video, live }

/// A command from the system: the notification, the lock screen, a
/// Bluetooth or wired headset, or audio focus.
enum MediaSessionCommand {
  play,
  pause,
  next,
  previous,
  seek,
  stop,

  /// Another app plays a short sound (navigation, notification): play
  /// quieter until [unduck].
  duck,
  unduck,
}

/// The state the system media session shows: notification, lock screen,
/// Bluetooth (AVRCP) metadata, the PiP window controls.
@immutable
class MediaSessionInfo {
  const MediaSessionInfo({
    required this.kind,
    required this.title,
    this.subtitle,
    this.album,
    this.artworkUri,
    this.duration = Duration.zero,
    this.position = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.ended = false,
    this.rate = 1.0,
    this.hasNext = false,
    this.hasPrevious = false,
    this.seekable = true,
    this.id,
    this.outsideName,
  });

  final MediaSessionKind kind;
  final String title;

  /// Artist of a track, the show of an episode, the channel of a stream.
  final String? subtitle;
  final String? album;

  /// Cover, poster or thumbnail: a file path, `file://`, `content://` or
  /// http(s) URI.
  final String? artworkUri;

  /// Zero: unknown (and a live stream).
  final Duration duration;
  final Duration position;
  final bool playing;
  final bool buffering;
  final bool ended;
  final double rate;
  final bool hasNext;
  final bool hasPrevious;

  /// The system may seek (a scrubber on the notification and lock screen).
  final bool seekable;

  /// Identifies the item (library id or URI); a new id is a new item.
  final String? id;

  /// The name the system gets instead of all of the above, whatever
  /// [SystemMediaSession.coverVideo] says (BUG-267). Null: its own.
  final String? outsideName;

  bool get live => kind == MediaSessionKind.live;

  /// The same playback under [name] alone: no title, show, channel or
  /// picture, and nothing of them in the id.
  MediaSessionInfo covered(String name) => MediaSessionInfo(
    kind: kind,
    title: name,
    duration: duration,
    position: position,
    playing: playing,
    buffering: buffering,
    ended: ended,
    rate: rate,
    hasNext: hasNext,
    hasPrevious: hasPrevious,
    seekable: seekable,
    id: name,
  );

  /// The same with the picture at [uri].
  MediaSessionInfo _withArtwork(String? uri) => MediaSessionInfo(
    kind: kind,
    title: title,
    subtitle: subtitle,
    album: album,
    artworkUri: uri,
    duration: duration,
    position: position,
    playing: playing,
    buffering: buffering,
    ended: ended,
    rate: rate,
    hasNext: hasNext,
    hasPrevious: hasPrevious,
    seekable: seekable,
    id: id,
  );

  Map<String, Object?> toMap() => {
    'kind': kind.name,
    'id': id ?? title,
    'title': title,
    'subtitle': subtitle,
    'album': album,
    'artworkUri': artworkUri,
    'durationMs': duration.inMilliseconds,
    'positionMs': position.inMilliseconds,
    'playing': playing,
    'buffering': buffering,
    'ended': ended,
    'rate': rate,
    'hasNext': hasNext,
    'hasPrevious': hasPrevious,
    'seekable': seekable && !live && duration > Duration.zero,
  };

  /// Same item and state, ignoring where the playhead is.
  bool sameExceptPosition(MediaSessionInfo o) =>
      kind == o.kind &&
      title == o.title &&
      subtitle == o.subtitle &&
      album == o.album &&
      artworkUri == o.artworkUri &&
      duration == o.duration &&
      playing == o.playing &&
      buffering == o.buffering &&
      ended == o.ended &&
      rate == o.rate &&
      hasNext == o.hasNext &&
      hasPrevious == o.hasPrevious &&
      seekable == o.seekable &&
      id == o.id;
}

/// Handles a [MediaSessionCommand]; [position] is set for
/// [MediaSessionCommand.seek].
typedef MediaSessionHandler =
    void Function(MediaSessionCommand command, Duration? position);

/// What a player gives the app's menu bar besides the system's commands
/// (UI-081): its own jump, the track panels and the volume. A null member
/// is an item the menu shows greyed out.
@immutable
class MediaSessionControls {
  const MediaSessionControls({
    this.seekBy,
    this.canSeek,
    this.openAudio,
    this.openSubtitles,
    this.changeVolume,
    this.toggleMute,
  });

  /// Jumps one step forward or back.
  final void Function({required bool forward})? seekBy;

  /// Whether [seekBy] does anything now.
  final bool Function()? canSeek;
  final VoidCallback? openAudio;
  final VoidCallback? openSubtitles;

  /// Louder or quieter by some points of 100.
  final ValueChanged<double>? changeVolume;
  final VoidCallback? toggleMute;
}

class _Changes extends ChangeNotifier {
  void ping() => notifyListeners();
}

/// The app's single system media session (PLAY-AND-008, ADR-0065).
///
/// On Android it drives a Media3 `MediaSessionService` whose player is a
/// `SimpleBasePlayer` bridge over our libmpv engine: the media notification
/// with artwork and controls, the lock screen, Bluetooth and headset
/// buttons, audio focus (ducking, pause on a call) and "becoming noisy"
/// (headphones unplugged). The music player and the video player [claim] it;
/// the one started last is shown and gets the commands, so a video on top of
/// paused music takes over the notification and gives it back on close.
///
/// On Windows it drives SystemMediaTransportControls (PLAY-DSK-006): the
/// media panel of the volume flyout and the lock screen, and the media keys,
/// also while another window is in front.
///
/// On iPhone, iPad and Mac it is Now Playing — the lock screen, Control
/// Center, headphones, the media keys — and on Linux MPRIS, the widget of
/// GNOME and KDE (PLAY-DSK-006, package `pa_media_session`).
///
/// Elsewhere (and in tests, unless [enabled]) it does nothing.
class SystemMediaSession {
  SystemMediaSession({
    MethodChannel? channel,
    bool? enabled,
    Duration Function()? clock,
  }) : _ownChannel = channel != null,
       _channel = channel ?? const MethodChannel(channelName),
       enabled = enabled ?? _platformHasSession,
       _clock = clock ?? _stopwatchClock() {
    if (this.enabled) _channel.setMethodCallHandler(_onCall);
  }

  // Not in tests on a desktop host: nobody answers the channel there.
  static bool get _platformHasSession =>
      !kIsWeb &&
      (Platform.isAndroid || !Platform.environment.containsKey('FLUTTER_TEST'));

  static const channelName = 'app.kinolune/media_session';

  /// The app-wide session.
  static final SystemMediaSession instance = SystemMediaSession();

  /// Position drift that is sent again; the system extrapolates the
  /// playhead from the last update while playing.
  static const positionTolerance = Duration(milliseconds: 1500);

  final MethodChannel _channel;
  final bool _ownChannel;
  final bool enabled;

  /// Linux has no native side: the session bus is spoken from Dart (not
  /// when a test brings a channel of its own).
  late final MprisSession? _mpris = !kIsWeb && Platform.isLinux && !_ownChannel
      ? MprisSession(onCommand: _onAction)
      : null;
  final Duration Function() _clock;
  final List<MediaSessionClaim> _claims = [];
  MediaSessionInfo? _sent;
  Duration _sentAt = Duration.zero;
  bool _cleared = true;

  static Duration Function() _stopwatchClock() {
    final w = Stopwatch()..start();
    return () => w.elapsed;
  }

  /// The claim the system shows now, if any.
  MediaSessionClaim? get active => _claims.isEmpty ? null : _claims.last;

  /// The name a film or a stream has in the system instead of its own; null:
  /// its own (BUG-267). The lock screen and the notification are seen without
  /// the app's PIN. The keys work all the same, and [MediaSessionClaim.info],
  /// what the app itself shows, stays as it is. Music keeps its names.
  String? Function()? coverVideo;

  /// [coverVideo] may answer differently now.
  void coverChanged() {
    final info = active?._info;
    if (info != null) _push(info);
  }

  MediaSessionInfo _outside(MediaSessionInfo info) {
    final name =
        info.outsideName ??
        (info.kind == MediaSessionKind.music ? null : coverVideo?.call());
    return name == null ? _pictured(info) : info.covered(name);
  }

  /// A file of this computer with the picture at a URI, for a system that
  /// should not fetch it by itself (DSN-078: a Linux desktop); null when it
  /// cannot be had. Without it the system gets the URI.
  Future<String?> Function(String uri)? artworkFile;

  /// The URI asked last, and its file once that is there.
  String? _artUri;
  String? _artFile;

  MediaSessionInfo _pictured(MediaSessionInfo info) {
    final find = artworkFile;
    final uri = info.artworkUri;
    if (find == null ||
        uri == null ||
        uri.startsWith('/') ||
        uri.startsWith('file:')) {
      return info;
    }
    if (uri != _artUri) {
      _artUri = uri;
      _artFile = null;
      unawaited(_findArt(find, uri));
    }
    return info._withArtwork(_artFile);
  }

  Future<void> _findArt(
    Future<String?> Function(String uri) find,
    String uri,
  ) async {
    String? file;
    try {
      file = await find(uri);
    } catch (e) {
      // Not [uri]: it may have a token in it.
      debugPrint('media session: no picture: ${e.runtimeType}');
    }
    if (file == null || uri != _artUri) return;
    _artFile = file;
    coverChanged();
  }

  final _Changes _changes = _Changes();
  bool _changeScheduled = false;

  /// Another player is on top, or the state of the one there changed (not
  /// its playhead). Out of the build: players claim in `initState`.
  Listenable get changes => _changes;

  void _changed() {
    if (_changeScheduled) return;
    _changeScheduled = true;
    scheduleMicrotask(() {
      _changeScheduled = false;
      _changes.ping();
    });
  }

  /// Starts showing [handler]'s playback; call [MediaSessionClaim.update]
  /// with its state and [MediaSessionClaim.release] when it is gone.
  /// [controls] are what the app's own menu may do with it.
  MediaSessionClaim claim(
    MediaSessionHandler handler, {
    String? debugLabel,
    MediaSessionControls? controls,
  }) {
    final c = MediaSessionClaim._(this, handler, debugLabel, controls);
    _claims.add(c);
    _sent = null; // the new top is sent in full
    _changed();
    return c;
  }

  void _update(MediaSessionClaim c, MediaSessionInfo info) {
    final before = c._info;
    c._info = info;
    if (!identical(active, c)) {
      // Started again under a newer claim (a book after a song): the system
      // follows what plays, and so do its buttons (BUG-663).
      if (!info.playing || (before?.playing ?? false)) return;
      _claims
        ..remove(c)
        ..add(c);
      _sent = null;
      _changed();
      _push(info);
      return;
    }
    if (before == null || !before.sameExceptPosition(info)) _changed();
    _push(info);
  }

  void _release(MediaSessionClaim c) {
    final wasTop = identical(active, c);
    _claims.remove(c);
    if (!wasTop) return;
    _changed();
    _sent = null;
    final top = active;
    final info = top?._info;
    if (info != null) {
      _push(info);
    } else {
      _clear();
    }
  }

  /// Where the system thinks the playhead is now.
  Duration _expectedPosition() {
    final s = _sent!;
    if (!s.playing || s.buffering || s.ended) return s.position;
    final dt = _clock() - _sentAt;
    return s.position + dt * s.rate;
  }

  void _push(MediaSessionInfo own) {
    final info = _outside(own);
    final last = _sent;
    if (last != null && last.sameExceptPosition(info)) {
      final drift = (info.position - _expectedPosition()).abs();
      if (drift < positionTolerance) return;
    }
    _sent = info;
    _sentAt = _clock();
    _cleared = false;
    if (!enabled) return;
    final map = info.toMap();
    unawaited(_mpris?.update(map) ?? _invoke('update', map));
  }

  void _clear() {
    _sent = null;
    if (_cleared) return;
    _cleared = true;
    if (!enabled) return;
    unawaited(_mpris?.clear() ?? _invoke('clear', null));
  }

  Future<void> _invoke(String method, Object? args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // No native side (a test host, another platform).
    } on PlatformException catch (e) {
      debugPrint('media session: $method failed: ${e.message}');
    }
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'command') return null;
    final args = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    final ms = args['positionMs'];
    _onAction(args['action'], ms is int ? Duration(milliseconds: ms) : null);
    return null;
  }

  void _onAction(Object? name, Duration? position) {
    final command = MediaSessionCommand.values
        .where((c) => c.name == name)
        .firstOrNull;
    if (command != null) dispatch(command, position);
  }

  /// Delivers [command] to the active claim (the native side, tests).
  @visibleForTesting
  void dispatch(MediaSessionCommand command, [Duration? position]) =>
      send(command, position);

  /// Sends [command] to whatever plays now, as the system would: the macOS
  /// menu bar's Playback menu (UI-022). Nothing plays: does nothing.
  void send(MediaSessionCommand command, [Duration? position]) {
    final top = active;
    if (top == null) return;
    top._handler(command, position);
  }

  /// What Play starts while nothing is in the session: the music queue of
  /// the last run, which the app shows but the system does not (BUG-287).
  void Function()? whenIdle;

  /// Play/Pause: pauses what plays, plays what is paused (UI-022).
  void togglePlay() {
    if (active == null) return whenIdle?.call();
    final info = active?.info;
    send(
      info != null && info.playing
          ? MediaSessionCommand.pause
          : MediaSessionCommand.play,
    );
  }

  /// One step of [seekBy] where the player has none of its own.
  static const seekStep = Duration(seconds: 10);

  /// Whether [seekBy] would move what plays now.
  bool get canSeek {
    final top = active;
    final info = top?.info;
    if (top == null || info == null) return false;
    final own = top.controls?.canSeek;
    if (own != null) return own();
    return info.seekable && !info.live && info.duration > Duration.zero;
  }

  /// A jump forward or back in what plays now (the menu bar, UI-081).
  void seekBy({required bool forward}) {
    if (!canSeek) return;
    final top = active!;
    final own = top.controls?.seekBy;
    if (own != null) return own(forward: forward);
    final info = top.info!;
    var to = info.position + (forward ? seekStep : -seekStep);
    if (to < Duration.zero) to = Duration.zero;
    if (to > info.duration) to = info.duration;
    send(MediaSessionCommand.seek, to);
  }
}

/// One player's hold on the [SystemMediaSession].
class MediaSessionClaim {
  MediaSessionClaim._(
    this._session,
    this._handler,
    this.debugLabel,
    this.controls,
  );

  final SystemMediaSession _session;
  final MediaSessionHandler _handler;
  final String? debugLabel;
  final MediaSessionControls? controls;
  MediaSessionInfo? _info;
  bool _released = false;

  /// The last state passed to [update].
  MediaSessionInfo? get info => _info;
  bool get released => _released;

  /// Shows [info] (if this claim is on top); cheap to call on every tick.
  void update(MediaSessionInfo info) {
    if (_released) return;
    _session._update(this, info);
  }

  /// Gives the session back to the previous claim, or removes the
  /// notification when there is none.
  void release() {
    if (_released) return;
    _released = true;
    _session._release(this);
  }

  @override
  String toString() => 'MediaSessionClaim(${debugLabel ?? ''})';
}
