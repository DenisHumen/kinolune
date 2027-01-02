// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pa_haptics/pa_haptics.dart';

import '../l10n/pa_player_strings.dart';
import '../play_request.dart';
import '../ui/focus_button.dart';
import '../ui/scroll_fade.dart';
import '../ui/tokens.dart';
import 'artwork.dart';
import 'music_player_controller.dart';
import 'music_queue.dart';
import 'playing_stage.dart';

/// Saves the tracks of the queue as a playlist (the app knows the
/// library; MUS-003 "Save as playlist").
typedef SaveQueueCallback = Future<void> Function(
  BuildContext context,
  List<PlayRequest> tracks,
);

/// The queue panel of Now Playing (01 §4.11): "Playing next" (Play Next /
/// Add to Queue), "Up next from: <source>", drag to reorder, swipe or ✕ to
/// remove, clear, save as playlist; and the History tab.
class NowPlayingQueue extends StatefulWidget {
  const NowPlayingQueue({
    super.key,
    required this.controller,
    this.onSave,
    this.tv = false,
  });

  final MusicPlayerController controller;

  /// For a remote: the panel takes the focus as it opens, and the handle of a
  /// song is a button that takes it up (BUG-769).
  final bool tv;

  /// Shows "Save as playlist" when set.
  final SaveQueueCallback? onSave;

  @override
  State<NowPlayingQueue> createState() => _NowPlayingQueueState();
}

class _NowPlayingQueueState extends State<NowPlayingQueue> {
  bool _history = false;

  MusicPlayerController get c => widget.controller;

  /// The handles of a TV, by the key of their entry: a song that moves is
  /// built anew in its new place.
  final _handles = <Object, FocusNode>{};

  final _rows = <Object, FocusNode>{};

  final _tabs = FocusNode(
    debugLabel: 'np-queue-tabs',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// Up from the songs comes to the tab that is open, not to the nearest one
  /// (BUG-825).
  void _toTabs(bool inside) {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    if (!inside ||
        !(keys.contains(LogicalKeyboardKey.arrowUp) ||
            keys.contains(LogicalKeyboardKey.arrowDown))) {
      return;
    }
    final tabs = _tabs.traversalDescendants.toList();
    if (tabs.length != 2) return;
    final open = tabs[_history ? 1 : 0];
    if (!open.hasPrimaryFocus) open.requestFocus();
  }

  /// The entry that moves with the arrows.
  Object? _held;

  @override
  void initState() {
    super.initState();
    if (!widget.tv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final first = c.queue.upNextEntries.firstOrNull;
      if (mounted && first != null) _row(first.key).requestFocus();
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final n in [..._handles.values, ..._rows.values]) {
      n.dispose();
    }
    super.dispose();
  }

  FocusNode _handle(Object key) =>
      _handles.putIfAbsent(key, () => FocusNode(debugLabel: 'np-queue-handle'));

  FocusNode _row(Object key) =>
      _rows.putIfAbsent(key, () => FocusNode(debugLabel: 'np-queue-row'));

  /// The remote goes on to the song that comes in the place of a removed one.
  void _remove(int index) {
    final up = c.queue.upNextEntries;
    final next = index + 1 < up.length
        ? up[index + 1].key
        : index > 0
        ? up[index - 1].key
        : null;
    unawaited(c.removeUpNext(index));
    if (!widget.tv || next == null) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) _row(next).requestFocus();
      })
      ..scheduleFrame();
  }

  /// Up and Down while a song is held. At the end of its part of the queue it
  /// stays.
  KeyEventResult _moveKey(KeyEvent e, Object key, int from, int to) {
    if (_held != key) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.escape ||
        e.logicalKey == LogicalKeyboardKey.goBack) {
      if (e is KeyDownEvent) setState(() => _held = null);
      return KeyEventResult.handled;
    }
    final by = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowUp => -1,
      LogicalKeyboardKey.arrowDown => 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight => 0,
      _ => null,
    };
    if (by == null) return KeyEventResult.ignored;
    if (e is KeyUpEvent || by == 0) return KeyEventResult.handled;
    final at = c.queue.upNextEntries.indexWhere((x) => x.key == key);
    final there = at + by;
    if (at < 0 || there < from || there >= to) return KeyEventResult.handled;
    unawaited(c.moveUpNext(at, there));
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || _held != key) return;
        final node = _handle(key)..requestFocus();
        if (node.context case final row?) {
          unawaited(Scrollable.ensureVisible(row, alignment: .5));
        }
      })
      ..scheduleFrame();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l = PaPlayerStrings.of(context);
    final save = widget.onSave;
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              // The tabs scroll sideways when large text makes them wider
              // than the panel (QA-009).
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Focus(
                    focusNode: _tabs,
                    includeSemantics: false,
                    onFocusChange: widget.tv ? _toTabs : null,
                    child: Row(
                      children: [
                        StageTab(
                          key: const ValueKey('np-tab-queue'),
                          label: l.queueTab,
                          selected: !_history,
                          onPressed: () => setState(() => _history = false),
                        ),
                        StageTab(
                          key: const ValueKey('np-tab-history'),
                          label: l.historyTab,
                          selected: _history,
                          onPressed: () => setState(() => _history = true),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!_history && save != null)
                FocusIconButton(
                  key: const ValueKey('np-save'),
                  icon: Icons.playlist_add_rounded,
                  tooltip: l.saveAsPlaylist,
                  size: 40,
                  onPressed: c.hasQueue
                      ? () => save(context, c.queue.ordered)
                      : null,
                ),
              if (!_history)
                FocusIconButton(
                  key: const ValueKey('np-clear'),
                  icon: Icons.clear_all_rounded,
                  tooltip: l.clearQueue,
                  size: 40,
                  onPressed: c.queue.upNext.isEmpty ? null : c.clearUpNext,
                ),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(child: _faded(_history ? _historyList(l) : _queueList(l))),
        ],
      ),
    );
  }

  Widget _message(String text) => Padding(
    padding: const EdgeInsets.all(16),
    child: Text(
      text,
      style: TextStyle(
        color: PaTokens.text.withValues(alpha: .76),
        fontSize: 15,
      ),
    ),
  );

  Widget _historyList(PaPlayerStrings l) {
    final recent = c.recent;
    if (recent.isEmpty) return _message(l.historyEmpty);
    return ListView.builder(
      key: const ValueKey('np-history'),
      itemCount: recent.length,
      itemBuilder: (context, i) {
        final t = recent[i];
        return FocusListRow(
          key: ValueKey('history-$i'),
          title: t.title,
          subtitle: t.artist,
          quiet: PaTokens.text.withValues(alpha: .76),
          leading: Artwork(request: t, size: 44, radius: 8),
          trailing: const SizedBox.shrink(),
          onPressed: () => c.playNow(t),
        );
      },
    );
  }

  Widget _queueList(PaPlayerStrings l) {
    final up = c.queue.upNextEntries;
    if (up.isEmpty) return _message(l.endOfQueue);
    final queued = c.queue.queuedCount;
    final source = c.source;
    return CustomScrollView(
      key: const ValueKey('np-queue'),
      slivers: [
        if (queued > 0) ...[
          _header(l.playingNext, 'np-section-queued'),
          _section(l, up, 0, queued),
        ],
        if (queued < up.length) ...[
          _header(
            source == null ? l.upNext : l.upNextFrom(source.label),
            'np-section-source',
          ),
          _section(l, up, queued, up.length),
        ],
      ],
    );
  }

  Widget _header(String text, String key) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      child: Text(
        text,
        key: ValueKey(key),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: PaTokens.text,
          fontSize: 16,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );

  /// Rows fade out at an edge instead of being cut.
  Widget _faded(Widget list) => ScrollFade(child: list);

  /// Up-next entries [from]..[to] as a list reorderable within itself.
  Widget _section(PaPlayerStrings l, List<QueueEntry> up, int from, int to) {
    final base = c.queue.position + 1;
    return SliverReorderableList(
      itemCount: to - from,
      // The row in hand is lifted off the others.
      proxyDecorator: (child, _, animation) => FadeTransition(
        opacity: animation.drive(Tween(begin: 1, end: .92)),
        child: Material(
          color: PaTokens.surface,
          elevation: 8,
          borderRadius: BorderRadius.circular(12),
          child: child,
        ),
      ),
      onReorder: (a, b) {
        // [b] counts the dragged row itself when it moves down.
        if (b > a) b--;
        c.moveUpNext(from + a, from + b);
      },
      itemBuilder: (context, i) {
        final index = from + i;
        final e = up[index];
        final t = e.request;
        return Dismissible(
          key: ValueKey('queue-entry-${e.key}'),
          direction: DismissDirection.endToStart,
          onDismissed: (_) {
            Haptics.play(HapticEvent.swipe); // UI-062
            c.removeUpNext(index);
          },
          background: Container(
            color: PaTokens.text.withValues(alpha: .14),
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 20),
            child: const Icon(Icons.delete_outline_rounded),
          ),
          child: FocusListRow(
            key: ValueKey('queue-${base + index}'),
            focusNode: widget.tv ? _row(e.key) : null,
            inHolder: true,
            title: t.title,
            subtitle: t.artist,
            quiet: PaTokens.text.withValues(alpha: .76),
            leading: Artwork(request: t, size: 44, radius: 8),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FocusIconButton(
                  key: ValueKey('queue-remove-${base + index}'),
                  icon: Icons.close_rounded,
                  tooltip: l.removeFromQueue,
                  size: 36,
                  onPressed: () => _remove(index),
                ),
                if (widget.tv)
                  Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, k) => _moveKey(k, e.key, from, to),
                    onFocusChange: (on) {
                      if (!on && _held == e.key) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted &&
                              _held == e.key &&
                              !_handle(e.key).hasFocus) {
                            setState(() => _held = null);
                          }
                        });
                      }
                    },
                    child: FocusIconButton(
                      key: ValueKey('queue-move-${base + index}'),
                      focusNode: _handle(e.key),
                      icon: _held == e.key
                          ? Icons.unfold_more_rounded
                          : Icons.drag_handle_rounded,
                      tooltip: _held == e.key ? l.movingInQueue : l.moveInQueue,
                      active: _held == e.key,
                      size: 36,
                      onPressed: () =>
                          setState(() => _held = _held == e.key ? null : e.key),
                    ),
                  )
                else
                  ReorderableDragStartListener(
                    key: ValueKey('queue-drag-${base + index}'),
                    index: i,
                    child: Tooltip(
                      message: l.dragToReorder,
                      child: Padding(
                        padding: EdgeInsets.all(6),
                        // In the colour of the row: dark under the remote.
                        child: Opacity(
                          opacity: .76,
                          child: Icon(Icons.drag_handle_rounded),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            onPressed: () => c.jumpTo(base + index),
          ),
        );
      },
    );
  }
}
