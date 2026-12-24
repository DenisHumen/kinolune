// SPDX-License-Identifier: MPL-2.0
//
// A live chat held back by the stream's latency (TWI-038): the phone's chat
// does not run ahead of the picture on the TV. Every batch waits [delay]
// after it arrived; turning the delay off releases what waits at once.

import 'dart:async';

import 'chat_model.dart';
import 'chat_settings.dart';

/// [inner] with every batch of updates held back by [delay].
class DelayedChatFeed implements ChatFeed {
  DelayedChatFeed(this.inner, {Duration delay = Duration.zero, this.onSent})
    // ignore: prefer_initializing_formals
    : _delay = delay {
    _sub = inner.updates.listen(
      _onBatch,
      onDone: () => _out.close(),
      onError: _out.addError,
    );
  }

  final ChatFeed inner;

  /// Called with the text of every message Twitch posted (TWI-039 on the
  /// TV too).
  final void Function(String text)? onSent;
  final _out = StreamController<List<ChatUpdate>>.broadcast();
  late final StreamSubscription<List<ChatUpdate>> _sub;
  final _waiting = <Timer>{};
  Duration _delay;

  /// How long batches wait now.
  Duration get delay => _delay;

  /// A new delay for later batches; [Duration.zero] also lets out what
  /// waits (in order, as the timers fire at once).
  set delay(Duration value) {
    _delay = value;
    if (value == Duration.zero) {
      // Timers cannot be fired early: re-arm them to zero.
      final pending = _pending.toList();
      _pending.clear();
      for (final t in _waiting) {
        t.cancel();
      }
      _waiting.clear();
      for (final batch in pending) {
        _out.add(batch);
      }
    }
  }

  final _pending = <List<ChatUpdate>>[];

  void _onBatch(List<ChatUpdate> batch) {
    if (_delay == Duration.zero && _pending.isEmpty) {
      _out.add(batch);
      return;
    }
    _pending.add(batch);
    late final Timer t;
    t = Timer(_delay, () {
      _waiting.remove(t);
      if (_pending.isEmpty || _out.isClosed) return;
      _out.add(_pending.removeAt(0));
    });
    _waiting.add(t);
  }

  @override
  String get channel => inner.channel;

  @override
  String? get channelId => inner.channelId;

  @override
  bool get canSend => inner.canSend;

  @override
  String? get ownLogin => inner.ownLogin;

  @override
  List<ChatEmote> get emotes => inner.emotes;

  @override
  Future<ChatSendResult> send(String text, {String? replyTo}) async {
    final result = await inner.send(text, replyTo: replyTo);
    if (result is ChatSent) onSent?.call(text);
    return result;
  }

  @override
  List<String> setFilters(ChatSettings settings) => inner.setFilters(settings);

  @override
  Stream<List<ChatUpdate>> get updates => _out.stream;

  bool _closed = false;

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    for (final t in _waiting) {
      t.cancel();
    }
    _waiting.clear();
    _pending.clear();
    unawaited(_sub.cancel());
    inner.close();
    if (!_out.isClosed) unawaited(_out.close());
  }
}
