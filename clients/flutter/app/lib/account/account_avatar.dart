// SPDX-License-Identifier: MPL-2.0
//
// SUB-042 (ADR-0222 §11): the photo of the signed-in cloud account. It is
// kept in memory only, under the session it was asked with: nothing of it is
// written to the device, and it goes with the session. The key names one
// version of the photo; it opens nothing without the session.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'account_backend.dart';

/// When the app asks for the Google photo after a sign-in: the backend
/// fetches it only after it has answered, and a slow download takes a while.
/// Each wait begins when the question before it was answered.
const kAvatarFollowUp = [Duration(seconds: 4), Duration(seconds: 8)];

class AccountAvatar extends ChangeNotifier {
  AccountAvatar(
    this._backend, {
    this.onSessionEnded,
    this.lookAgainAfter = kAvatarFollowUp,
  });

  final AccountBackend? _backend;

  /// The backend said that the session is over.
  final Future<void> Function()? onSessionEnded;

  /// See [kAvatarFollowUp].
  final List<Duration> lookAgainAfter;

  /// Which session the photo is of; a new one with every sign-in. A late
  /// answer of an older one changes nothing.
  int _session = 0;
  String? _token;

  bool _supported = false;
  String? _key;
  Uint8List? _bytes;

  /// The key [_bytes] were downloaded with; null for the photo just sent.
  String? _bytesKey;
  MemoryImage? _image;
  String? _loading;
  bool _saving = false;
  bool _disposed = false;
  Timer? _again;

  /// Grows when the person changes the photo: what the backend was asked
  /// before that says nothing about it any more.
  int _changes = 0;

  /// The backend keeps photos (an older one does not).
  bool get supported => _supported;

  /// The account has a photo, shown already or not.
  bool get exists => _key != null;

  /// A new photo or the removal is on its way.
  bool get saving => _saving;

  /// The photo to draw; null without one and until it is here.
  MemoryImage? get image => switch (_bytes) {
    null => null,
    final b => _image ??= MemoryImage(b),
  };

  @visibleForTesting
  Uint8List? get bytes => _bytes;

  /// A session began (a sign-in, or the saved one at the start).
  void begin(String token) {
    _clear();
    _token = token;
  }

  /// The session is over: nothing of the photo stays.
  void end() {
    final shown = _supported || _bytes != null || _saving;
    _clear();
    _token = null;
    if (shown) _tell();
  }

  void _clear() {
    _session++;
    _again?.cancel();
    _again = null;
    _supported = false;
    _key = null;
    _loading = null;
    _saving = false;
    _show(null, null);
  }

  void _show(Uint8List? bytes, String? key) {
    // Only a photo that was drawn is in the cache.
    if (_image case final old?) imageCache.evict(old);
    _image = null;
    _bytes = bytes;
    _bytesKey = key;
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  /// Take it before asking for the account, give it to [take] with the
  /// answer.
  int get mark => _changes;

  /// What `GET v1/account` said, asked at [mark].
  void take(CloudAccount account, int mark) => _take(account, mark);

  void _take(CloudAccount account, int mark, {bool once = false}) {
    if (_token == null || mark != _changes) return;
    final before = (_supported, _key);
    _supported = _backend is AccountAvatarSource && account.avatars;
    _key = _supported ? account.avatarKey : null;
    if (_key == null) {
      _show(null, null);
    } else if (_key != _bytesKey) {
      unawaited(_load(_key!, once: once));
    }
    if (before != (_supported, _key)) _tell();
  }

  /// Downloads the photo [key]. The old one stays until the new one is
  /// here; a failure is silent, the next refresh tries again.
  Future<void> _load(String key, {bool once = false}) async {
    final backend = _backend;
    final token = _token;
    if (backend is! AccountAvatarSource || token == null) return;
    if (_loading == key) return;
    _loading = key;
    final session = _session;
    bool late() => _session != session || _key != key;
    try {
      final bytes = await (backend as AccountAvatarSource).avatar(token, key);
      if (late()) return;
      if (bytes != null) {
        _show(bytes, key);
        _tell();
      } else if (!once) {
        // Changed on another device a moment ago: one question, one more
        // try, no loop.
        _loading = null;
        await _ask(once: true);
      }
    } on AccountException catch (e) {
      // The code only: the message may name the address with the key.
      debugPrint('Account photo not loaded: ${e.code}');
      if (e.code == 'unauthorized' && !late()) await onSessionEnded?.call();
    } finally {
      if (_session == session && _loading == key) _loading = null;
    }
  }

  /// Asks for the account and takes only the photo from it.
  Future<void> _ask({bool once = false}) async {
    final token = _token;
    if (_backend == null || token == null) return;
    final session = _session;
    final asked = mark;
    try {
      final account = await _backend.account(token);
      if (_session == session) _take(account, asked, once: once);
    } on AccountException catch (e) {
      debugPrint('Account photo not known: ${e.code}');
    }
  }

  /// After a fresh sign-in with Google: its photo may come a moment later.
  /// Asks until it is there, as often as [lookAgainAfter] says.
  void lookAgain() => _lookAfter(lookAgainAfter);

  void _lookAfter(List<Duration> waits) {
    if (_token == null || !_supported || _key != null || waits.isEmpty) return;
    final session = _session;
    final asked = mark;
    bool off() => _session != session || asked != _changes || _key != null;
    _again?.cancel();
    _again = Timer(waits.first, () async {
      if (off()) return;
      await _ask();
      if (!off()) _lookAfter(waits.sublist(1));
    });
  }

  /// The account page opened: the photo may have changed on another device.
  void lookNow() {
    if (_supported && !_saving) unawaited(_ask());
  }

  /// Sends [png] as the new photo. True when it is saved, false when the
  /// session ended meanwhile; throws [AccountException], the old photo
  /// stays.
  Future<bool> set(Uint8List png) => _change((source, token) async {
    final key = await source.setAvatar(token, png);
    return () {
      _key = key;
      // What was sent, until the backend's own drawing of it is here.
      _show(png, null);
      unawaited(_load(key));
    };
  });

  /// Takes the photo away, also for later sign-ins; like [set].
  Future<bool> remove() => _change((source, token) async {
    await source.removeAvatar(token);
    return () {
      _key = null;
      _show(null, null);
    };
  });

  Future<bool> _change(
    Future<VoidCallback> Function(AccountAvatarSource source, String token)
    send,
  ) async {
    final backend = _backend;
    final token = _token;
    if (backend is! AccountAvatarSource || token == null || _saving) {
      return false;
    }
    final session = _session;
    _changes++;
    _saving = true;
    _tell();
    try {
      final done = await send(backend as AccountAvatarSource, token);
      if (_session != session) return false;
      done();
      return true;
    } on AccountException catch (e) {
      if (_session != session) return false;
      if (e.code == 'unauthorized') await onSessionEnded?.call();
      rethrow;
    } finally {
      if (_session == session) {
        // Also after a failure: the answer may be what was lost.
        _changes++;
        _saving = false;
        _tell();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _clear();
    super.dispose();
  }
}
