// SPDX-License-Identifier: MPL-2.0
//
// The chat on the phone while the stream plays on a TV or a computer
// (TWI-038, ADR-NNNN). The playing device tells the family which live
// stream it plays (the `tw` sync message, sealed with the family key,
// resent every 10 s, «ended» when it stops). A phone of the family shows
// «На “ТВ” идёт <канал> — Открыть чат» and connects to that chat by itself:
// anonymous to read, its own sign-in to write. No token ever travels and
// the TV forwards nothing. A link the TV user sends «на телефон» (TWI-037)
// arrives the same way.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../sync/device_sync.dart';

/// Version of the state JSON.
const twitchWatchVersion = 1;

/// The playing device resends its state this often.
const twitchWatchResend = Duration(seconds: 10);

/// A state not heard of for this long is over (the device went quiet).
const twitchWatchTtl = Duration(seconds: 30);

/// The live stream a device plays.
@immutable
class TwitchWatchState {
  const TwitchWatchState({
    required this.login,
    this.userId,
    this.displayName,
    this.title,
    this.latencyMs,
  });

  final String login;
  final String? userId;
  final String? displayName;

  /// The stream title.
  final String? title;

  /// How far the picture is behind the broadcaster: the phone's chat
  /// waits as long, so it does not run ahead of the TV.
  final int? latencyMs;

  String get name =>
      (displayName?.trim().isNotEmpty ?? false) ? displayName! : login;

  Map<String, Object?> toJson() => {
    'v': twitchWatchVersion,
    'login': login,
    'userId': ?userId,
    'displayName': ?displayName,
    'title': ?title,
    'latencyMs': ?latencyMs,
  };

  /// Null for JSON this version cannot read.
  static TwitchWatchState? fromJson(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      final login = j['login'];
      if (login is! String || !_login.hasMatch(login)) return null;
      String? str(String k) => j[k] is String ? j[k] as String : null;
      final latency = j['latencyMs'];
      return TwitchWatchState(
        login: login.toLowerCase(),
        userId: str('userId'),
        displayName: str('displayName'),
        title: str('title'),
        latencyMs: latency is int && latency >= 0 && latency <= 120000
            ? latency
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  static final _login = RegExp(r'^[A-Za-z0-9_]{1,25}$');

  @override
  bool operator ==(Object other) =>
      other is TwitchWatchState &&
      other.login == login &&
      other.userId == userId &&
      other.displayName == displayName &&
      other.title == title &&
      other.latencyMs == latencyMs;

  @override
  int get hashCode => Object.hash(login, userId, displayName, title, latencyMs);
}

/// A stream another device of the family plays.
@immutable
class RemoteTwitchWatch {
  const RemoteTwitchWatch({
    required this.deviceId,
    this.deviceName,
    required this.state,
    required this.seenAt,
    this.ended = false,
  });

  final String deviceId;
  final String? deviceName;
  final TwitchWatchState state;

  /// When this device last heard of it.
  final DateTime seenAt;

  /// The device said it stopped, or went quiet for [twitchWatchTtl].
  final bool ended;
}

/// What changed on a device (for an open chat screen).
sealed class TwitchWatchChange {
  const TwitchWatchChange(this.deviceId);
  final String deviceId;
}

/// The device moved to another channel (a raid, another stream).
class TwitchWatchSwitched extends TwitchWatchChange {
  const TwitchWatchSwitched(super.deviceId, this.from, this.to);
  final TwitchWatchState from;
  final TwitchWatchState to;
}

/// The stream on the device is over.
class TwitchWatchEnded extends TwitchWatchChange {
  const TwitchWatchEnded(super.deviceId);
}

/// Both sides of TWI-038 over [sync].
class TwitchWatchController extends ChangeNotifier {
  TwitchWatchController(this.sync, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DeviceSync sync;
  final DateTime Function() _clock;

  StreamSubscription<SyncEvent>? _sub;
  Timer? _sweep;

  // ---- The playing device ----

  TwitchWatchState? _mine;
  Timer? _resend;

  /// What this device plays now (null: no live stream).
  TwitchWatchState? get watching => _mine;

  /// This device plays [state]: the family hears now and every
  /// [twitchWatchResend]. Again with another state (channel, latency):
  /// sent at once when the channel or title changed.
  void startWatching(TwitchWatchState state) {
    final changed =
        _mine == null ||
        _mine!.login != state.login ||
        _mine!.title != state.title;
    _mine = state;
    _resend ??= Timer.periodic(twitchWatchResend, (_) => _sendMine());
    if (changed) _sendMine();
  }

  /// This device stopped playing a live stream; with [login], only if it
  /// is still that channel (a newer player took over otherwise).
  void stopWatching({String? login}) {
    final was = _mine;
    if (login != null && was?.login != login) return;
    _resend?.cancel();
    _resend = null;
    _mine = null;
    if (was != null) {
      unawaited(_send(TwitchWatchAction.ended, jsonEncode(was.toJson()), null));
    }
  }

  void _sendMine() {
    final s = _mine;
    if (s == null) return;
    unawaited(_send(TwitchWatchAction.watching, jsonEncode(s.toJson()), null));
  }

  /// Sends [url] to open on [to] (a phone; null: every device). False
  /// when sync does not run.
  /// [kind] tells the phone what the link is for: `twitch-sign-in` — the
  /// Twitch activation page of this TV's sign-in (TWI-021).
  Future<bool> sendLink(String url, {String? to, String? kind}) => _send(
    TwitchWatchAction.link,
    jsonEncode({'v': 1, 'url': url, 'kind': ?kind}),
    to,
  );

  /// The phone posted [text] in the chat of [login] that [to] plays:
  /// the «Отправлено» bubble shows there too (TWI-039).
  Future<bool> sendSent(String login, String text, {required String to}) =>
      _send(
        TwitchWatchAction.sent,
        jsonEncode({'v': 1, 'login': login, 'text': _clip(text)}),
        to,
      );

  /// At most 500 characters: Twitch's own message limit.
  static String _clip(String text) =>
      text.length <= 500 ? text : text.substring(0, 500);

  Future<bool> _send(TwitchWatchAction action, String state, String? to) async {
    try {
      return await sync.sendTwitchWatch(action, state: state, to: to);
    } catch (e) {
      debugPrint('Twitch watch ${action.name}: $e');
      return false;
    }
  }

  // ---- The phone ----

  final _remote = <String, RemoteTwitchWatch>{};
  final _changes = StreamController<TwitchWatchChange>.broadcast();
  final _links =
      StreamController<
        ({String deviceId, String? name, String url, String? kind})
      >.broadcast();
  final _started = StreamController<RemoteTwitchWatch>.broadcast();
  final _sent =
      StreamController<
        ({String deviceId, String? name, String text})
      >.broadcast();

  /// Chat messages another device posted to the stream this device plays
  /// (the TV shows the «Отправлено» bubble).
  Stream<({String deviceId, String? name, String text})> get sent =>
      _sent.stream;

  /// Streams other devices play now, newest first (ended ones left out).
  List<RemoteTwitchWatch> get streams {
    final list = _remote.values.where((r) => !r.ended).toList()
      ..sort((a, b) => b.seenAt.compareTo(a.seenAt));
    return list;
  }

  /// The stream of [deviceId], ended or not; null if never heard.
  RemoteTwitchWatch? of(String deviceId) => _remote[deviceId];

  /// Channel switches and ends, for an open chat screen.
  Stream<TwitchWatchChange> get changes => _changes.stream;

  /// A device started a stream (or another channel): the phone's banner.
  Stream<RemoteTwitchWatch> get started => _started.stream;

  /// Links sent here to open (TWI-037 «Открыть на телефоне»).
  Stream<({String deviceId, String? name, String url, String? kind})>
  get links => _links.stream;

  /// Starts listening to the family.
  void start() {
    _sub ??= sync.events
        .where((e) => e.kind == SyncEventKind.twitchWatch && e.twitch != null)
        .listen((e) => onFrame(e.twitch!));
  }

  /// A one-shot check [twitchWatchTtl] after the last frame, only while
  /// another device plays something (no timer otherwise).
  void _armSweep() {
    _sweep?.cancel();
    _sweep = null;
    if (_remote.values.every((r) => r.ended)) return;
    _sweep = Timer(twitchWatchTtl + const Duration(seconds: 1), () {
      _sweep = null;
      sweep();
      _armSweep();
    });
  }

  /// One frame of another device (public for tests).
  @visibleForTesting
  void onFrame(TwitchWatchFrame f) {
    switch (f.action) {
      case TwitchWatchAction.link:
        final url = _url(f.state);
        if (url != null) {
          _links.add((
            deviceId: f.deviceId,
            name: f.deviceName,
            url: url,
            kind: _field(f.state, 'kind', 32),
          ));
        }
      case TwitchWatchAction.sent:
        final text = _text(f.state);
        final mine = _mine;
        // Only for the stream this device still plays.
        if (text != null && mine != null && _login(f.state) == mine.login) {
          _sent.add((deviceId: f.deviceId, name: f.deviceName, text: text));
        }
      case TwitchWatchAction.ended:
        final was = _remote[f.deviceId];
        if (was == null || was.ended) return;
        _remote[f.deviceId] = RemoteTwitchWatch(
          deviceId: was.deviceId,
          deviceName: f.deviceName ?? was.deviceName,
          state: was.state,
          seenAt: _clock(),
          ended: true,
        );
        _changes.add(TwitchWatchEnded(f.deviceId));
        _armSweep();
        notifyListeners();
      case TwitchWatchAction.watching:
        final state = TwitchWatchState.fromJson(f.state);
        if (state == null) return;
        final was = _remote[f.deviceId];
        final now = RemoteTwitchWatch(
          deviceId: f.deviceId,
          deviceName: f.deviceName ?? was?.deviceName,
          state: state,
          seenAt: _clock(),
        );
        _remote[f.deviceId] = now;
        if (was == null || was.ended) {
          _started.add(now);
        } else if (was.state.login != state.login) {
          _changes.add(TwitchWatchSwitched(f.deviceId, was.state, state));
          _started.add(now);
        }
        _armSweep();
        if (was?.state != state || (was?.ended ?? true)) notifyListeners();
    }
  }

  /// Streams not heard of for [twitchWatchTtl] end (public for tests).
  @visibleForTesting
  void sweep() {
    final now = _clock();
    var changed = false;
    for (final r in _remote.values.toList()) {
      if (r.ended || now.difference(r.seenAt) < twitchWatchTtl) continue;
      _remote[r.deviceId] = RemoteTwitchWatch(
        deviceId: r.deviceId,
        deviceName: r.deviceName,
        state: r.state,
        seenAt: r.seenAt,
        ended: true,
      );
      _changes.add(TwitchWatchEnded(r.deviceId));
      changed = true;
    }
    if (changed) notifyListeners();
  }

  static String? _text(String state) => _field(state, 'text', 500);
  static String? _login(String state) => _field(state, 'login', 25);

  static String? _field(String state, String key, int max) {
    try {
      final j = jsonDecode(state);
      final v = j is Map ? j[key] : null;
      return v is String && v.isNotEmpty && v.length <= max ? v : null;
    } catch (_) {
      return null;
    }
  }

  static String? _url(String state) {
    try {
      final j = jsonDecode(state);
      final url = j is Map ? j['url'] : null;
      return url is String && url.length <= 2048 ? url : null;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    stopWatching();
    _sub?.cancel();
    _sweep?.cancel();
    _changes.close();
    _links.close();
    _started.close();
    _sent.close();
    super.dispose();
  }
}
