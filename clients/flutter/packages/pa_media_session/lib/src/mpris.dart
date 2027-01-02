// SPDX-License-Identifier: MPL-2.0
//
// MPRIS 2 (https://specifications.freedesktop.org/mpris-spec/latest/): the
// media widget of GNOME and KDE, the lock screen, the media keys and
// `playerctl` see what plays and control it. The player is on the bus only
// while something plays or is paused.

import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

/// A command of the desktop: `play`, `pause`, `next`, `previous`, `stop` or
/// `seek` (with the position).
typedef MprisCommand = void Function(String action, Duration? position);

class MprisSession {
  MprisSession({
    required this.onCommand,
    this.identity = 'Kinolune',
    this.desktopEntry = 'app.kinolune',
    DBusClient Function()? connect,
    Duration Function()? clock,
  }) : _connect = connect ?? DBusClient.session,
       _clock = clock ?? _stopwatch();

  static const busName = 'org.mpris.MediaPlayer2.kinolune';

  final MprisCommand onCommand;

  /// The name people see.
  final String identity;

  /// The `.desktop` file without its extension: the icon.
  final String desktopEntry;
  final DBusClient Function() _connect;
  final Duration Function() _clock;

  DBusClient? _client;
  _MprisObject? _object;
  Future<void> _queue = Future.value();

  /// No session bus here (a container, a bare window manager): it is asked
  /// once, then left alone.
  bool _absent = false;

  static Duration Function() _stopwatch() {
    final w = Stopwatch()..start();
    return () => w.elapsed;
  }

  /// Shows [info] (`MediaSessionInfo.toMap`).
  Future<void> update(Map<String, Object?> info) =>
      _later(() => _update(_State(info, _clock())));

  /// Nothing plays: leaves the bus.
  Future<void> clear() => _later(_clear);

  /// One after another: a bus answers in its own time.
  Future<void> _later(Future<void> Function() work) =>
      _queue = _queue.then((_) async {
        if (_absent) return;
        try {
          await work();
        } catch (e) {
          debugPrint('MPRIS: $e');
          if (_object == null) _absent = true;
        }
      });

  Future<void> _update(_State next) async {
    final shown = _object;
    if (shown != null) return shown.change(next);
    final client = _client ??= _connect();
    final object = _MprisObject(this, next);
    await client.registerObject(object);
    await client.requestName(busName, flags: {DBusRequestNameFlag.doNotQueue});
    _object = object;
  }

  Future<void> _clear() async {
    final client = _client;
    final object = _object;
    _client = null;
    _object = null;
    if (client == null) return;
    if (object != null) {
      await client.releaseName(busName);
      await client.unregisterObject(object);
    }
    await client.close();
  }
}

class _State {
  _State(this.info, this.at);

  final Map<String, Object?> info;

  /// When [info] was true.
  final Duration at;

  bool flag(String key) => info[key] == true;
  int ms(String key) => (info[key] as int?) ?? 0;
  String? text(String key) {
    final v = info[key] as String?;
    return v == null || v.isEmpty ? null : v;
  }

  double get rate => (info['rate'] as num?)?.toDouble() ?? 1;

  String get status => flag('ended')
      ? 'Stopped'
      : flag('playing')
      ? 'Playing'
      : 'Paused';

  int positionMs(Duration now) {
    final moving = flag('playing') && !flag('buffering') && !flag('ended');
    final ms =
        this.ms('positionMs') +
        (moving ? (now - at).inMilliseconds * rate : 0).round();
    final end = this.ms('durationMs');
    return end > 0 ? ms.clamp(0, end) : ms;
  }

  /// A track of MPRIS is an object path of its own.
  DBusObjectPath get track {
    final id = '${info['id']}'.hashCode.toUnsigned(32).toRadixString(16);
    return DBusObjectPath('/app/kinolune/track/$id');
  }

  /// An address of this process (the core's stream proxy): it has a token in
  /// it, which is not for every program on the bus.
  static bool _own(String url) => switch (Uri.tryParse(url)?.host) {
    null || 'localhost' || '127.0.0.1' || '::1' => true,
    _ => false,
  };

  DBusValue get metadata {
    final art = text('artworkUri');
    final uri = art == null
        ? null
        : art.startsWith('/')
        ? Uri.file(art).toString()
        : art.startsWith('file:') || art.startsWith('http') && !_own(art)
        ? art
        : null;
    final subtitle = text('subtitle');
    final album = text('album');
    return DBusDict.stringVariant({
      'mpris:trackid': track,
      'xesam:title': DBusString(text('title') ?? ''),
      if (ms('durationMs') > 0)
        'mpris:length': DBusInt64(ms('durationMs') * 1000),
      'mpris:artUrl': ?(uri == null ? null : DBusString(uri)),
      // Always there: without the field GNOME writes «Unknown artist» under
      // the title of a film (BUG-281).
      'xesam:artist': DBusArray.string([?subtitle]),
      'xesam:album': ?(album == null ? null : DBusString(album)),
    });
  }

  /// Everything the desktop is told of when it changes.
  Map<String, DBusValue> get watched => {
    'PlaybackStatus': DBusString(status),
    'Rate': DBusDouble(rate),
    'Metadata': metadata,
    'CanGoNext': DBusBoolean(flag('hasNext')),
    'CanGoPrevious': DBusBoolean(flag('hasPrevious')),
    'CanSeek': DBusBoolean(flag('seekable')),
  };
}

const _root = 'org.mpris.MediaPlayer2';
const _player = 'org.mpris.MediaPlayer2.Player';

class _MprisObject extends DBusObject {
  _MprisObject(this.session, this.state)
    : super(DBusObjectPath('/org/mpris/MediaPlayer2'));

  final MprisSession session;
  _State state;

  Future<void> change(_State next) async {
    final before = state.watched;
    final expected = state.positionMs(session._clock());
    state = next;
    final changed = {
      for (final MapEntry(:key, :value) in next.watched.entries)
        if (before[key] != value) key: value,
    };
    if (changed.isNotEmpty) {
      await emitPropertiesChanged(_player, changedProperties: changed);
    }
    // The position is not announced but counted on; a jump is told.
    final now = next.positionMs(session._clock());
    if ((now - expected).abs() > 1000) {
      await emitSignal(_player, 'Seeked', [DBusInt64(now * 1000)]);
    }
  }

  Map<String, DBusValue> _properties(String interface) => switch (interface) {
    _root => {
      'CanQuit': const DBusBoolean(false),
      'CanRaise': const DBusBoolean(false),
      'HasTrackList': const DBusBoolean(false),
      'Identity': DBusString(session.identity),
      'DesktopEntry': DBusString(session.desktopEntry),
      'SupportedUriSchemes': DBusArray.string([]),
      'SupportedMimeTypes': DBusArray.string([]),
    },
    _player => {
      ...state.watched,
      'Position': DBusInt64(state.positionMs(session._clock()) * 1000),
      'MinimumRate': const DBusDouble(1),
      'MaximumRate': const DBusDouble(1),
      'Volume': const DBusDouble(1),
      'CanPlay': const DBusBoolean(true),
      'CanPause': const DBusBoolean(true),
      'CanControl': const DBusBoolean(true),
    },
    _ => const {},
  };

  @override
  List<DBusIntrospectInterface> introspect() => [
    for (final i in [_root, _player])
      DBusIntrospectInterface(
        i,
        methods: [
          for (final m in i == _root ? _rootMethods : _playerMethods)
            DBusIntrospectMethod(
              m,
              args: [
                if (m == 'Seek')
                  DBusIntrospectArgument(
                    DBusSignature('x'),
                    DBusArgumentDirection.in_,
                    name: 'Offset',
                  ),
                if (m == 'SetPosition') ...[
                  DBusIntrospectArgument(
                    DBusSignature('o'),
                    DBusArgumentDirection.in_,
                    name: 'TrackId',
                  ),
                  DBusIntrospectArgument(
                    DBusSignature('x'),
                    DBusArgumentDirection.in_,
                    name: 'Position',
                  ),
                ],
              ],
            ),
        ],
        signals: [
          if (i == _player)
            DBusIntrospectSignal(
              'Seeked',
              args: [
                DBusIntrospectArgument(
                  DBusSignature('x'),
                  DBusArgumentDirection.out,
                  name: 'Position',
                ),
              ],
            ),
        ],
        properties: [
          for (final MapEntry(:key, :value) in _properties(i).entries)
            DBusIntrospectProperty(
              key,
              value.signature,
              access: DBusPropertyAccess.read,
            ),
        ],
      ),
  ];

  static const _rootMethods = ['Raise', 'Quit'];
  static const _playerMethods = [
    'Next',
    'Previous',
    'Pause',
    'PlayPause',
    'Stop',
    'Play',
    'Seek',
    'SetPosition',
  ];

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface == _root && _rootMethods.contains(call.name)) {
      return DBusMethodSuccessResponse();
    }
    if (call.interface != _player) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    void send(String action, [int? ms]) => session.onCommand(
      action,
      ms == null ? null : Duration(milliseconds: ms),
    );
    switch (call.name) {
      case 'Next':
        if (state.flag('hasNext')) send('next');
      case 'Previous':
        if (state.flag('hasPrevious')) send('previous');
      case 'Pause':
        send('pause');
      case 'Play':
        send('play');
      case 'PlayPause':
        send(state.flag('playing') ? 'pause' : 'play');
      case 'Stop':
        send('stop');
      case 'Seek':
        if (call.signature != DBusSignature('x')) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        if (!state.flag('seekable')) break;
        final to =
            state.positionMs(session._clock()) +
            call.values[0].asInt64() ~/ 1000;
        // Past the end it is «next», by the specification.
        if (to > state.ms('durationMs') && state.flag('hasNext')) {
          send('next');
        } else {
          send('seek', to.clamp(0, state.ms('durationMs')));
        }
      case 'SetPosition':
        if (call.signature != DBusSignature('ox')) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        final ms = call.values[1].asInt64() ~/ 1000;
        // Meant for a track that has just changed: ignored.
        if (state.flag('seekable') &&
            call.values[0].asObjectPath() == state.track &&
            ms >= 0 &&
            ms <= state.ms('durationMs')) {
          send('seek', ms);
        }
      default:
        return DBusMethodErrorResponse.unknownMethod();
    }
    return DBusMethodSuccessResponse();
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final value = _properties(interface)[name];
    return value == null
        ? DBusMethodErrorResponse.unknownProperty()
        : DBusGetPropertyResponse(value);
  }

  /// Volume and rate stay the player's own.
  @override
  Future<DBusMethodResponse> setProperty(
    String interface,
    String name,
    DBusValue value,
  ) async => _properties(interface).containsKey(name)
      ? DBusMethodErrorResponse.propertyReadOnly()
      : DBusMethodErrorResponse.unknownProperty();

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(_properties(interface));
}
