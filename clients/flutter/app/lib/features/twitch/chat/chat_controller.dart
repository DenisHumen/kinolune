// SPDX-License-Identifier: MPL-2.0
//
// State of one chat view (TWI-012, research 06 §3.3): a ring buffer of the
// last [ChatController.capacity] lines, a pause while the user reads older
// lines ("N new messages"), moderation applied in place, TV thinning and
// the images the core has downloaded. TWI-024: room modes, recent chatters
// for @-autocomplete, and viewer settings (the core filters new messages;
// a user blocked here also disappears from the lines on screen).
// TWI-049: the line being answered, the mentions of the user (the
// "Mentions" tab), each viewer's lines of this session (the viewer card)
// and viewers hidden for this session only. TWI-052: threads of replies.

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'chat_model.dart';
import 'chat_settings.dart';

/// Names remembered for @-autocomplete.
const kRecentChatters = 100;

/// Mentions kept for the "Mentions" tab.
const kMentionCapacity = 100;

/// Lines of one viewer kept for the viewer card.
const kViewerLines = 30;

/// Viewers whose lines are kept (the least recent are forgotten).
const kViewersKept = 300;

class ChatController extends ChangeNotifier {
  ChatController(
    this.feed, {
    this.capacity = 500,
    this.maxLinesPerSecond,
    DateTime Function()? clock,
  }) : assert(capacity > 0),
       _clock = clock ?? DateTime.now {
    _sub = feed.updates.listen(apply, onDone: _onDone);
  }

  /// Lines kept on screen; older ones drop out (ring buffer).
  final int capacity;

  /// TV thinning: at most this many new lines per second are shown, the
  /// rest are counted in [skipped] (`+N`). `null`: everything.
  final int? maxLinesPerSecond;

  final ChatFeed feed;
  final DateTime Function() _clock;
  late final StreamSubscription<List<ChatUpdate>> _sub;

  final _lines = ListQueue<ChatLine>();
  final _pending = ListQueue<ChatLine>();
  final _byId = <String, ChatLine>{};
  final _images = <String, ChatImage>{};
  var _following = true;
  var _skipped = 0;
  var _skippedNow = 0;
  var _imagesVersion = 0;
  var _windowStart = DateTime.fromMillisecondsSinceEpoch(0);
  var _windowCount = 0;
  var _systemSeq = 0;
  var _disposed = false;

  ChatConnection _connection = ChatConnection.connecting;
  ChatRoomModes _roomModes = const ChatRoomModes();
  ChatSettings _settings = const ChatSettings();
  List<String> _filterErrors = const [];

  /// Display names of recent authors, most recent first (lower-case key
  /// to keep one entry per user).
  final _chatters = <String, String>{};

  final _mentions = ListQueue<ChatLine>();
  var _mentionsRead = 0;
  var _mentionsTotal = 0;

  /// Lines of each viewer this session (lower-case login), least recent
  /// viewer first.
  final _byUser = <String, ListQueue<ChatLine>>{};

  /// Viewers hidden for this session only (lower-case logins).
  final _hidden = <String>{};
  ChatLine? _replyTarget;

  /// Lines on screen, oldest first.
  int get length => _lines.length;
  ChatLine operator [](int index) => _lines.elementAt(index);
  Iterable<ChatLine> get lines => _lines;

  /// Lines that arrived while the view was paused ("N new messages").
  int get unseen => _pending.length;

  /// `true` while new lines go straight to the list.
  bool get following => _following;

  /// Lines dropped by TV thinning in the last full second (`+N`).
  int get skipped => _skipped;

  /// Bumped when an image arrives: lines with emotes redraw.
  int get imagesVersion => _imagesVersion;

  ChatConnection get connection => _connection;

  /// Current room modes (TWI-024).
  ChatRoomModes get roomModes => _roomModes;

  /// Viewer settings in effect.
  ChatSettings get settings => _settings;

  /// Problems of word rules the core skipped (bad regular expressions).
  List<String> get filterErrors => _filterErrors;

  /// Mentions of the user, oldest first (TWI-049).
  Iterable<ChatLine> get mentions => _mentions;

  /// Mentions that arrived since the tab was last looked at.
  int get unreadMentions => _mentionsTotal - _mentionsRead;

  /// Mentions of this session, forgotten ones left out.
  int get mentionTotal => _mentionsTotal;

  /// The "Mentions" tab is on screen: everything there is read.
  void markMentionsRead() {
    if (_mentionsRead == _mentionsTotal) return;
    _mentionsRead = _mentionsTotal;
    if (!_disposed) notifyListeners();
  }

  /// The line the next message answers; null: a plain message.
  ChatLine? get replyTarget => _replyTarget;

  /// The next message answers [line] (only a user's message).
  void replyTo(ChatLine line) {
    if (line.kind != ChatLineKind.message || line.id.isEmpty) return;
    _replyTarget = line;
    notifyListeners();
  }

  /// Back to a plain message.
  void cancelReply() {
    if (_replyTarget == null) return;
    _replyTarget = null;
    if (!_disposed) notifyListeners();
  }

  /// A line still kept (on screen, collected while paused, or in a
  /// viewer's history); null when it is gone.
  ChatLine? lineById(String id) => _byId[id];

  /// The thread [line] belongs to, as far as its lines are still kept: the
  /// first line, then the replies in order. A first line that is gone comes
  /// from the quote of its earliest direct reply (TWI-052).
  List<ChatLine> threadOf(ChatLine line) {
    final root = line.threadId ?? line.id;
    final seen = <ChatLine>{};
    for (final l in [
      ..._lines,
      ..._pending,
      for (final own in _byUser.values) ...own,
    ]) {
      if (l.kind == ChatLineKind.message && l.threadId == root) seen.add(l);
    }
    if (line.isReply) seen.add(line);
    final replies = seen.toList();
    // The lines come from several lists: back to the order of the chat.
    if (replies.every((l) => l.timeMs != null)) {
      final order = {for (final (i, l) in replies.indexed) l: i};
      replies.sort((a, b) {
        final t = a.timeMs!.compareTo(b.timeMs!);
        return t != 0 ? t : order[a]!.compareTo(order[b]!);
      });
    }
    var first = _byId[root] ?? (line.id == root ? line : null);
    if (first == null) {
      for (final own in _byUser.values) {
        first ??= own.where((l) => l.id == root).firstOrNull;
      }
    }
    if (first == null) {
      final quote = replies.where((l) => l.replyParentId == root).firstOrNull;
      if (quote != null) {
        first = ChatLine(
          id: root,
          login: quote.replyParentLogin ?? '',
          displayName: quote.replyTo ?? '',
          fragments: [ChatFragment.text(quote.replyParentBody ?? '')],
        );
      }
    }
    return [?first, ...replies];
  }

  /// [login]'s lines of this session, oldest first (the viewer card).
  List<ChatLine> messagesOf(String login) =>
      List.of(_byUser[login.toLowerCase()] ?? const <ChatLine>[]);

  /// Hidden for this session only (the viewer card's "Hide for me"
  /// without a profile to save it in).
  bool isHidden(String login) => _hidden.contains(login.toLowerCase());

  /// Hides [login]'s lines for this session: those on screen go away,
  /// new ones are not shown.
  void hideUser(String login) {
    final key = login.toLowerCase();
    if (key.isEmpty || !_hidden.add(key)) return;
    _forget((l) => l.login.toLowerCase() == key);
    notifyListeners();
  }

  /// Removes lines matching [drop] everywhere they are kept.
  void _forget(bool Function(ChatLine) drop) {
    bool match(ChatLine l) =>
        l.kind == ChatLineKind.message && l.login.isNotEmpty && drop(l);
    for (final l in [..._lines, ..._pending].where(match)) {
      _byId.remove(l.id);
      _chatters.remove(l.login.toLowerCase());
      _byUser.remove(l.login.toLowerCase());
    }
    _lines.removeWhere(match);
    _pending.removeWhere(match);
    final before = _mentions.length;
    _mentions.removeWhere(match);
    final gone = before - _mentions.length;
    if (gone > 0) {
      _mentionsTotal -= gone;
      _mentionsRead = math.min(_mentionsRead, _mentionsTotal);
    }
    if (_replyTarget case final r? when match(r)) _replyTarget = null;
  }

  /// Recent authors' names for @-autocomplete, most recent first.
  List<String> get recentChatters =>
      _chatters.values.toList().reversed.toList();

  /// Applies viewer settings: the core filters new messages; lines of a
  /// blocked user already on screen go away now.
  void applySettings(ChatSettings settings) {
    _settings = settings;
    _filterErrors = feed.setFilters(settings);
    _forget((l) => settings.isBlocked(l.login));
    if (!_disposed) notifyListeners();
  }

  /// Image of [key] when the core has it on disk.
  ChatImage? image(String key) => _images[key];

  /// The user scrolled up: keep the list still, collect new lines.
  void pause() {
    if (!_following) return;
    _following = false;
    notifyListeners();
  }

  /// Back at the newest line: show what was collected.
  void resume() {
    if (_following && _pending.isEmpty) return;
    _following = true;
    while (_pending.isNotEmpty) {
      _push(_pending.removeFirst());
    }
    notifyListeners();
  }

  /// Applies one batch from the feed (public for tests).
  void apply(List<ChatUpdate> batch) {
    if (_disposed) return;
    for (final u in batch) {
      switch (u) {
        case LineAdded(:final line):
          _add(line);
        case LinesReplaced(:final lines):
          _clearAll();
          _following = true;
          for (final l in lines.skip(math.max(0, lines.length - capacity))) {
            _push(l);
          }
        case LineDeleted(:final messageId):
          final line = _byId[messageId];
          if (line != null && line.fate == ChatLineFate.shown) {
            line.fate = ChatLineFate.deleted;
          }
        case UserCleared(
          :final userId,
          :final login,
          :final seconds,
          :final banned,
        ):
          final fate = banned
              ? ChatLineFate.banned
              : (seconds != null
                    ? ChatLineFate.timedOut
                    : ChatLineFate.deleted);
          for (final l in [..._lines, ..._pending]) {
            if (l.kind == ChatLineKind.message &&
                (l.userId == userId || (userId.isEmpty && l.login == login))) {
              l.fate = fate;
            }
          }
          if (banned) {
            _addSystem(UserBannedText(login));
          } else if (seconds != null) {
            _addSystem(UserTimedOutText(login, seconds));
          }
        case ChatCleared():
          _clearAll();
          _addSystem(const ChatClearedText());
        case ServerNotice(:final text):
          _addSystem(ServerNoticeText(text));
        case ConnectionChanged(:final state):
          _connection = state;
        case ImageReady(:final image):
          _images[image.key] = image;
          _imagesVersion++;
        case RoomModesChanged(:final modes):
          _roomModes = modes;
      }
    }
    notifyListeners();
  }

  void _clearAll() {
    _lines.clear();
    _pending.clear();
    _byId.clear();
    _byUser.clear();
    _replyTarget = null;
  }

  void _addSystem(ChatSystemText text) {
    _systemSeq++;
    _add(ChatLine.system('system-$_systemSeq', text), thin: false);
  }

  void _add(ChatLine line, {bool thin = true}) {
    if (line.kind == ChatLineKind.message && line.login.isNotEmpty) {
      // Before thinning: a name seen but not shown still completes.
      final key = line.login.toLowerCase();
      if (_hidden.contains(key)) return;
      // A mention is never thinned away: it waits in its tab.
      if (line.mention) {
        _mentions.addLast(line);
        _mentionsTotal++;
        if (_mentions.length > kMentionCapacity) {
          _mentions.removeFirst();
        }
      }
      var own = _byUser.remove(key);
      if (own == null && _byUser.length >= kViewersKept) {
        _byUser.remove(_byUser.keys.first);
      }
      own ??= ListQueue<ChatLine>();
      own.addLast(line);
      if (own.length > kViewerLines) own.removeFirst();
      _byUser[key] = own;
      _chatters.remove(key);
      _chatters[key] = line.displayName.isEmpty
          ? line.login
          : (line.displayName.toLowerCase() == key
                ? line.displayName
                : line.login);
      if (_chatters.length > kRecentChatters) {
        _chatters.remove(_chatters.keys.first);
      }
    }
    if (thin && _thinned()) return;
    if (_following) {
      _push(line);
    } else {
      _pending.addLast(line);
      _byId[line.id] = line;
      while (_pending.length > capacity) {
        _byId.remove(_pending.removeFirst().id);
      }
    }
  }

  bool _thinned() {
    final max = maxLinesPerSecond;
    if (max == null) return false;
    final now = _clock();
    if (now.difference(_windowStart) >= const Duration(seconds: 1)) {
      _skipped = _skippedNow;
      _skippedNow = 0;
      _windowStart = now;
      _windowCount = 0;
    }
    _windowCount++;
    if (_windowCount <= max) return false;
    _skippedNow++;
    return true;
  }

  void _push(ChatLine line) {
    _lines.addLast(line);
    _byId[line.id] = line;
    while (_lines.length > capacity) {
      final old = _lines.removeFirst();
      if (identical(_byId[old.id], old)) _byId.remove(old.id);
    }
  }

  void _onDone() {
    if (_disposed) return;
    _connection = ChatConnection.stopped;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sub.cancel();
    feed.close();
    super.dispose();
  }
}
