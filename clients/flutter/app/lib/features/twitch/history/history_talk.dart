// SPDX-License-Identifier: MPL-2.0
//
// The whole conversation with one person (TWI-053): days and channels, the
// newest at the bottom, older lines while scrolling up, a search inside it.
// Opened from the people of the history, from a viewer's card, a chat line
// and a thread of replies.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import '../../../l10n/l10n.dart';
import '../../../screens/twitch/twitch_widgets.dart'
    show TwitchAccountAvatar, categoryColor;
import '../../../services/app_services.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_history.dart';
import '../../../widgets/art_room.dart' show ColourRoomSource;
import '../../../widgets/moon.dart';
import '../../../widgets/thing_row.dart' show RowButton;
import 'history_forget.dart';
import 'history_line_sheet.dart';
import 'history_widgets.dart';

/// Whom a conversation is with: a Twitch id (may be empty), the login and
/// the name to show.
typedef TalkWith = ({String userId, String login, String name});

/// Opens the whole conversation with [who]. [leavePlayer]: from the chat of
/// a player. [avatar]: the picture of the person, where it is known.
Future<void> openTwitchTalk(
  BuildContext context,
  TalkWith who, {
  bool leavePlayer = false,
  String? avatar,
}) async {
  if (Services.read(context).visibleHistory == null) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          TwitchTalkScreen(who: who, leavePlayer: leavePlayer, avatar: avatar),
    ),
  );
}

class TwitchTalkScreen extends StatefulWidget {
  const TwitchTalkScreen({
    super.key,
    required this.who,
    this.leavePlayer = false,
    this.avatar,
  });

  final String? avatar;
  final TalkWith who;
  final bool leavePlayer;

  @override
  State<TwitchTalkScreen> createState() => _TwitchTalkScreenState();
}

class _TwitchTalkScreenState extends State<TwitchTalkScreen> with HistoryWatch {
  final _text = TextEditingController();
  @override
  late TwitchHistory history;
  var _started = false;

  CoreHistoryPerson? _person;

  /// The newest first; null: not read yet.
  List<CoreHistoryLine>? _lines;
  var _query = '';
  var _more = false;
  var _failed = false;

  /// The next page could not be read.
  var _nextFailed = false;
  var _loading = false;
  var _turn = 0;
  final _hidden = <String>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    history = Services.read(context).visibleHistory!;
    unawaited(_load());
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  void historyChanged() => unawaited(_load());

  Future<List<CoreHistoryLine>> _page(
    int person, {
    int? before,
    int limit = kHistoryPage,
  }) => _query.isEmpty
      ? history.talk(person, before: before, limit: limit)
      : history.search(_query, person: person, before: before, limit: limit);

  Future<void> _load() async {
    final turn = ++_turn;
    bool stale() => !mounted || turn != _turn;
    _loading = true;
    int? seen;
    try {
      await history.open();
      seen = history.revision;
      final person = await history.person(
        userId: widget.who.userId,
        login: widget.who.login,
      );
      if (stale()) return;
      // As many as are on the page: what another device deleted goes, the
      // place in the list stays.
      final had = _lines?.length ?? 0;
      final limit = had > kHistoryPage ? had : kHistoryPage;
      final lines = person == null
          ? const <CoreHistoryLine>[]
          : await _page(person.id, limit: limit);
      if (stale()) return;
      setState(() {
        _person = person;
        _lines = lines;
        _more = lines.length >= limit;
        _failed = false;
        _nextFailed = false;
        if (person == null && _query.isNotEmpty) {
          // Deleted under a search: there is nothing left to search in.
          _query = '';
          _text.clear();
        }
      });
    } catch (e) {
      debugPrint('Chat history: $e');
      if (stale()) return;
      seen = null;
      // What is on the page stays readable; the next look tries again.
      if (_lines == null) setState(() => _failed = true);
    } finally {
      if (turn == _turn) _loading = false;
    }
    if (mounted) watchHistory(seen);
  }

  Future<void> _next() async {
    final person = _person;
    final lines = _lines;
    if (_loading || !_more || !mounted || person == null || lines == null) {
      return;
    }
    final turn = ++_turn;
    _loading = true;
    try {
      final next = await _page(person.id, before: lines.last.cursor);
      if (!mounted || turn != _turn) return;
      setState(() {
        _lines = [...lines, ...next];
        _more = next.length >= kHistoryPage;
        _nextFailed = false;
      });
    } catch (e) {
      debugPrint('Chat history: $e');
      if (mounted && turn == _turn) setState(() => _nextFailed = true);
    } finally {
      if (turn == _turn) _loading = false;
    }
  }

  void _search(String q) {
    if (q == _query) return;
    setState(() {
      _query = q;
      _lines = null;
      _failed = false;
    });
    unawaited(_load());
  }

  void _retry() {
    setState(() {
      _failed = false;
      _lines = null;
    });
    unawaited(_load());
  }

  Future<void> _delete() async {
    final p = _person;
    if (p == null) return;
    final done = await confirmForget(
      context,
      history,
      CoreForgetScope.person,
      id: p.userId,
      login: p.login,
      name: widget.who.name,
      lines: p.lines,
    );
    if (done && mounted) Navigator.of(context).pop();
  }

  Future<void> _open(CoreHistoryLine line) => showHistoryLineSheet(
    context,
    line: line,
    history: history,
    inTalk: true,
    leavePlayer: widget.leavePlayer,
    onHide: (id, {required hidden}) {
      if (!mounted) return;
      setState(() => hidden ? _hidden.add(id) : _hidden.remove(id));
    },
  );

  Widget _list(BuildContext context, List<CoreHistoryLine> lines) {
    final tv = KDensity.of(context).isTv;
    return HistoryList(
      child: ListView.builder(
        key: const ValueKey('twitch-talk-list'),
        reverse: true,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: historyListPadding(context),
        itemCount: lines.length + (_nextFailed ? 1 : 0),
        findChildIndexCallback: historyRowFinder([
          for (final line in lines) ValueKey(line.id),
        ]),
        itemBuilder: (context, i) {
          if (i == lines.length) {
            return HistoryWidth(
              key: const ValueKey('row-failed'),
              rows: true,
              child: HistoryMore(
                buttonKey: const ValueKey('twitch-history-more-failed'),
                label: context.l10n.twitchHistoryMoreFailed,
                onPressed: _next,
              ),
            );
          }
          if (_more && !_nextFailed && i >= lines.length - kHistoryAhead) {
            scheduleMicrotask(_next);
          }
          final line = lines[i];
          final day = historyDay(line.tsMs);
          final older = i + 1 < lines.length ? lines[i + 1] : null;
          final starts =
              older == null ||
              older.channel != line.channel ||
              historyDay(older.tsMs) != day;
          return HistoryWidth(
            key: ValueKey(line.id),
            rows: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (starts) HistoryDayHeader(channel: line.channel, day: day),
                HistoryLineRow(
                  line: line,
                  history: history,
                  autofocus: tv && i == 0 && _query.isEmpty,
                  onActivate: () => _open(line),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _body(BuildContext context) {
    final l = context.l10n;
    final all = _lines;
    if (_failed || all == null) {
      return HistoryWait(failed: _failed, onRetry: _retry);
    }
    final lines = [
      for (final line in all)
        if (!_hidden.contains(line.id)) line,
    ];
    if (lines.isNotEmpty) return _list(context, lines);
    if (_query.isNotEmpty) return const HistoryNothing();
    return MoonPage(
      key: const ValueKey('twitch-talk-empty'),
      title: l.twitchHistoryTalkEmpty(widget.who.name),
      message: l.twitchHistoryEmptyHint,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final empty = !_failed && (_lines?.isEmpty ?? false) && _query.isEmpty;
    return HistoryPage(
      key: const ValueKey('twitch-talk-page'),
      title: widget.who.name,
      // The moon of an empty page is its only lamp.
      lead: empty
          ? null
          : _TalkLamp(
              who: widget.who,
              avatar: widget.avatar,
              size: d.isTv ? 40 : 36,
            ),
      actions: [
        if (_person != null)
          RowButton(
            key: const ValueKey('twitch-talk-delete'),
            label: l.twitchHistoryDeleteTalk,
            icon: Icons.delete_outline_rounded,
            filled: true,
            onPressed: _delete,
          ),
      ],
      search: _person == null
          ? null
          : HistorySearchField(
              key: const ValueKey('twitch-talk-search'),
              controller: _text,
              hint: l.twitchHistorySearchTalk,
              onChanged: _search,
            ),
      body: _body(context),
    );
  }
}

/// Whom the conversation is with: a small lamp in the colour of the person's
/// disc, before the name (DSN-054, a page about a person).
class _TalkLamp extends StatelessWidget {
  const _TalkLamp({
    required this.who,
    required this.avatar,
    required this.size,
  });

  final TalkWith who;
  final String? avatar;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          left: -size * .6,
          right: -size * .6,
          top: -size * .6,
          bottom: -size * .6,
          child: IgnorePointer(
            child: ColourRoomSource(
              colour: categoryColor(who.login),
              place: who.login,
              child: const SizedBox.expand(),
            ),
          ),
        ),
        // The title says who it is.
        ExcludeSemantics(
          child: TwitchAccountAvatar(
            login: who.login,
            name: who.name,
            url: avatar,
            size: size,
          ),
        ),
      ],
    ),
  );
}
