// SPDX-License-Identifier: MPL-2.0
//
// The history of the Twitch chat (TWI-053): the people the user talked
// with and a search over people and words, with the lines grouped by
// channel and day. Opened from «Streams»; one conversation is in
// history_talk.dart.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import '../../../l10n/l10n.dart';
import '../../../screens/twitch/twitch_play.dart' show showTwitchSignIn;
import '../../../screens/twitch/twitch_widgets.dart' show TwitchAccountAvatar;
import '../../../services/app_services.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_history.dart';
import '../../../widgets/cards.dart' show EmptyState;
import '../../../widgets/focusable.dart';
import '../../../widgets/k_panel.dart';
import '../../../widgets/page_bar.dart';
import 'history_line_sheet.dart';
import 'history_settings_page.dart';
import 'history_talk.dart';
import 'history_widgets.dart';

/// Opens the history; nothing without one.
Future<void> openTwitchHistory(BuildContext context) async {
  if (Services.read(context).visibleHistory == null) return;
  await Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const TwitchHistoryScreen()));
}

/// «Переписка» of the «Streams» section.
class TwitchHistoryScreen extends StatefulWidget {
  const TwitchHistoryScreen({super.key});

  @override
  State<TwitchHistoryScreen> createState() => _TwitchHistoryScreenState();
}

class _TwitchHistoryScreenState extends State<TwitchHistoryScreen>
    with HistoryWatch {
  final _text = TextEditingController();
  @override
  late TwitchHistory history;
  var _started = false;

  var _query = '';
  List<CoreHistoryPerson>? _people;
  var _lines = const <CoreHistoryLine>[];
  var _recent = const <CoreHistoryLine>[];
  var _more = false;
  var _moreRecent = false;

  /// Recent lines read, with those that are conversations too, and the
  /// place of the next page.
  var _recentRead = 0;
  int? _recentCursor;

  /// Of the last answer that is on the page.
  int? _shownRevision;

  /// The next page could not be read.
  var _nextFailed = false;
  final _avatars = <String, String>{};
  final _asked = <String>{};
  var _peopleLimit = kHistoryPage;
  var _failed = false;
  var _loading = false;

  /// The settings: is anything kept, was the sync asked.
  CoreHistoryStatus? _status;
  final _hidden = <String>{};

  /// A newer request makes the answer of an older one worthless.
  var _turn = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    history = Services.read(context).visibleHistory!;
    unawaited(_load());
    unawaited(_loadStatus());
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  void historyChanged() {
    unawaited(_load());
    unawaited(_loadStatus());
  }

  Future<void> _loadStatus() async {
    try {
      final s = await history.status();
      if (mounted) setState(() => _status = s);
    } catch (e) {
      debugPrint('Chat history: $e');
    }
  }

  Future<void> _load() async {
    final turn = ++_turn;
    final q = _query;
    bool stale() => !mounted || turn != _turn;
    _loading = true;
    int? seen;
    try {
      await history.open();
      seen = history.revision;
      // As many as are on the page: what another device deleted goes, the
      // place in the list stays.
      int enough(int n) => n > kHistoryPage ? n : kHistoryPage;
      final limit = enough(_lines.length);
      final recentLimit = enough(_recentRead);
      final (people, lines) = await (
        history.people(q, limit: q.isEmpty ? _peopleLimit : 5),
        q.isEmpty
            ? Future.value(const <CoreHistoryLine>[])
            : history.search(q, limit: limit),
      ).wait;
      // A newer search does not wait for the rest of this one.
      if (stale()) return;
      final recent = q.isEmpty
          ? const <CoreHistoryLine>[]
          : await history.searchRecent(q, limit: recentLimit);
      if (stale()) return;
      setState(() {
        _people = people;
        _lines = lines;
        _more = q.isEmpty
            ? people.length >= _peopleLimit
            : lines.length >= limit;
        _recent = const [];
        _recentRead = 0;
        _addRecent(recent, recentLimit);
        _failed = false;
        _nextFailed = false;
      });
      unawaited(_loadAvatars(people));
    } catch (e) {
      debugPrint('Chat history: $e');
      if (stale()) return;
      seen = null;
      // What is on the page stays readable; the next look tries again.
      if (_people == null) setState(() => _failed = true);
    } finally {
      if (turn == _turn) _loading = false;
    }
    _shownRevision = seen;
    if (mounted) watchHistory(seen);
  }

  /// A page of the recent chat; what is a conversation too is shown once.
  void _addRecent(List<CoreHistoryLine> page, int limit) {
    final known = {for (final l in _lines) l.id};
    _recent = [
      ..._recent,
      for (final l in page)
        if (!known.contains(l.id)) l,
    ];
    _recentRead += page.length;
    _recentCursor = page.isEmpty ? _recentCursor : page.last.cursor;
    _moreRecent = page.length >= limit;
  }

  /// The next page of the people or the conversations. While the recent
  /// chat stands below, only by hand: a page put in above would throw the
  /// reader back.
  Future<void> _next() => _page(() async {
    if (_query.isEmpty) {
      final limit = _peopleLimit + kHistoryPage;
      final people = await history.people('', limit: limit);
      return () {
        _peopleLimit = limit;
        _people = people;
        _more = people.length >= limit;
        unawaited(_loadAvatars(people));
      };
    }
    final next = await history.search(_query, before: _lines.last.cursor);
    return () {
      _lines = [..._lines, ...next];
      _more = next.length >= kHistoryPage;
      final known = {for (final l in next) l.id};
      _recent = [
        for (final l in _recent)
          if (!known.contains(l.id)) l,
      ];
    };
  });

  Future<void> _nextRecent() => _page(() async {
    final next = await history.searchRecent(_query, before: _recentCursor);
    return () => _addRecent(next, kHistoryPage);
  });

  /// Reads a page with [read] and shows it with what that returns.
  Future<void> _page(Future<VoidCallback> Function() read) async {
    if (_loading || !mounted) return;
    final turn = ++_turn;
    _loading = true;
    try {
      final show = await read();
      if (!mounted || turn != _turn) return;
      setState(() {
        show();
        _nextFailed = false;
      });
    } catch (e) {
      debugPrint('Chat history: $e');
      if (mounted && turn == _turn) setState(() => _nextFailed = true);
    } finally {
      if (turn == _turn) _loading = false;
    }
  }

  /// Pictures of the people from Twitch, as on the card of a viewer.
  Future<void> _loadAvatars(List<CoreHistoryPerson> people) async {
    final twitch = Services.read(context).twitch;
    if (twitch.account == null) return;
    final ids = [
      for (final p in people)
        if (p.userId.isNotEmpty && _asked.add(p.userId)) p.userId,
    ];
    for (var i = 0; i < ids.length; i += 100) {
      try {
        final users = await twitch.backend.users(
          ids: ids.sublist(i, i + 100 < ids.length ? i + 100 : ids.length),
        );
        if (!mounted) return;
        setState(() {
          for (final u in users) {
            if ((u.userId, u.avatarUrl) case (final id?, final url?)) {
              _avatars[id] = url;
            }
          }
        });
      } catch (e) {
        debugPrint('Chat history: avatars: $e');
        return;
      }
    }
  }

  void _search(String q) {
    if (q == _query) return;
    setState(() {
      _query = q;
      _people = null;
      _lines = const [];
      _recent = const [];
      _recentRead = 0;
      _failed = false;
    });
    unawaited(_load());
  }

  void _retry() {
    setState(() {
      _failed = false;
      _people = null;
    });
    unawaited(_load());
  }

  Future<void> _answerSync(bool on) async {
    try {
      await history.setSync(on);
    } catch (e) {
      debugPrint('Chat history: $e');
    }
    await _loadStatus();
  }

  Future<void> _open(CoreHistoryLine line) => showHistoryLineSheet(
    context,
    line: line,
    history: history,
    onHide: (id, {required hidden}) {
      if (!mounted) return;
      setState(() => hidden ? _hidden.add(id) : _hidden.remove(id));
    },
  );

  /// Not answered yet, and there is something to sync and somebody to sync
  /// with.
  bool get _askSync {
    final s = _status;
    return s != null &&
        s.sync_ == null &&
        s.lines > 0 &&
        Services.read(context).sync.paired;
  }

  /// The rows, each with a key of its own: a row keeps the focus when
  /// others come above it.
  List<(Key, Widget)> _rows(BuildContext context) {
    final l = context.l10n;
    final people = _people!;
    List<CoreHistoryLine> shown(List<CoreHistoryLine> lines) => [
      for (final line in lines)
        if (!_hidden.contains(line.id)) line,
    ];
    final kept = shown(_lines);
    final recent = shown(_recent);
    List<(Key, Widget)> grouped(String part, List<CoreHistoryLine> lines) => [
      for (final g in groupHistory(lines)) ...[
        (
          ValueKey('row-day-$part-${g.day}-${g.channel}'),
          HistoryDayHeader(channel: g.channel, day: g.day),
        ),
        for (final line in g.lines)
          (
            ValueKey('row-line-$part-${line.id}'),
            HistoryLineRow(
              line: line,
              history: history,
              onActivate: () => _open(line),
            ),
          ),
      ],
    ];
    final retry = HistoryMore(
      buttonKey: const ValueKey('twitch-history-more-failed'),
      label: l.twitchHistoryMoreFailed,
      onPressed: recent.isEmpty ? _next : _nextRecent,
    );
    return [
      if (_query.isEmpty && _askSync)
        (
          const ValueKey('row-sync'),
          _SyncQuestion(onAnswer: (on) => unawaited(_answerSync(on))),
        ),
      if (_query.isNotEmpty && people.isNotEmpty)
        (const ValueKey('row-people'), _SectionTitle(l.twitchHistoryPeople)),
      for (final (i, p) in people.indexed)
        (
          ValueKey('row-person-${p.id}'),
          _PersonRow(
            person: p,
            avatar: _avatars[p.userId],
            autofocus: _query.isEmpty && i == 0,
            onOpen: () => _openTalk(p),
          ),
        ),
      if (kept.isNotEmpty) ...[
        (const ValueKey('row-kept'), _SectionTitle(l.twitchHistoryTitle)),
        ...grouped('kept', kept),
        if (_more && _query.isNotEmpty && recent.isNotEmpty)
          (
            const ValueKey('row-kept-more'),
            HistoryMore(
              buttonKey: const ValueKey('twitch-history-kept-more'),
              label: l.twitchRailShowMore,
              onPressed: _next,
            ),
          ),
      ],
      if (recent.isNotEmpty) ...[
        (
          const ValueKey('row-recent'),
          _SectionTitle(
            l.twitchHistoryRecent,
            subtitle: l.twitchHistoryRecentHint,
          ),
        ),
        ...grouped('recent', recent),
      ],
      if (_nextFailed) (const ValueKey('row-failed'), retry),
    ];
  }

  Future<void> _openTalk(CoreHistoryPerson p) async {
    await openTwitchTalk(context, (
      userId: p.userId,
      login: p.login,
      name: p.displayName.isEmpty ? p.login : p.displayName,
    ));
    // It may have been deleted there.
    if (mounted && history.revision != _shownRevision) historyChanged();
  }

  Widget _empty(BuildContext context) {
    final l = context.l10n;
    if (_query.isNotEmpty) return const HistoryNothing();
    if (_status?.keep == false) {
      return EmptyState(
        key: const ValueKey('twitch-history-off'),
        icon: Icons.forum_outlined,
        title: l.twitchHistoryOff,
        message: l.twitchHistoryOffHint,
        action: KButton(
          key: const ValueKey('twitch-history-open-settings'),
          label: l.twitchHistorySettings,
          icon: Icons.tune_rounded,
          autofocus: true,
          onPressed: () => openTwitchHistorySettings(context),
        ),
      );
    }
    final twitch = Services.of(context).twitch;
    final signIn = twitch.account == null && twitch.backend.canSignIn;
    return EmptyState(
      key: const ValueKey('twitch-history-empty'),
      icon: Icons.forum_outlined,
      title: l.twitchHistoryEmpty,
      message: signIn ? l.twitchHistoryEmptySignIn : l.twitchHistoryEmptyHint,
      action: signIn
          ? KButton(
              key: const ValueKey('twitch-history-sign-in'),
              label: l.twitchSignIn,
              icon: Icons.login_rounded,
              autofocus: true,
              onPressed: () async {
                await showTwitchSignIn(context, chat: true);
                if (mounted) setState(() {});
              },
            )
          // Something for the remote to stand on.
          : KButton(
              key: const ValueKey('twitch-history-open-settings'),
              label: l.twitchHistorySettings,
              icon: Icons.tune_rounded,
              autofocus: true,
              onPressed: () => openTwitchHistorySettings(context),
            ),
    );
  }

  Widget _body(BuildContext context) {
    final people = _people;
    if (_failed || people == null) {
      return HistoryWait(failed: _failed, onRetry: _retry);
    }
    if (people.isEmpty && _lines.isEmpty && _recent.isEmpty) {
      return _empty(context);
    }
    final rows = _rows(context);
    // The end of the list belongs to its last section.
    final (more, next) = _query.isEmpty || _recent.isEmpty
        ? (_more, _next)
        : (_moreRecent, _nextRecent);
    return ListView.builder(
      key: const ValueKey('twitch-history-list'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: historyListPadding(context),
      itemCount: rows.length,
      findChildIndexCallback: historyRowFinder([for (final r in rows) r.$1]),
      itemBuilder: (context, i) {
        if (more && !_nextFailed && i >= rows.length - kHistoryAhead) {
          scheduleMicrotask(next);
        }
        final (key, row) = rows[i];
        return HistoryWidth(key: key, rows: true, child: row);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    return Scaffold(
      key: const ValueKey('twitch-history-page'),
      appBar: kLargeTitleBar(
        context,
        l.twitchHistoryTitle,
        centerTitle: false,
        actions: [
          IconButton(
            key: const ValueKey('twitch-history-settings'),
            tooltip: l.twitchHistorySettings,
            icon: const Icon(Icons.tune_rounded),
            onPressed: () => openTwitchHistorySettings(context),
          ),
          SizedBox(width: d.isTv ? d.pageInsets.right : 8),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HistorySearchField(
            key: const ValueKey('twitch-history-search'),
            controller: _text,
            hint: l.twitchHistorySearch,
            onChanged: _search,
          ),
          Expanded(child: _body(context)),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.subtitle});
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: d.type.headline,
                fontWeight: FontWeight.w600,
                color: KColors.textPrimary,
              ),
            ),
            if (subtitle case final s?)
              Text(
                s,
                style: TextStyle(
                  fontSize: d.type.caption,
                  color: KColors.textSecondary,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// From this text size on the date stands under the name, not beside it.
const _kStacked = 1.3;

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.person,
    required this.avatar,
    required this.autofocus,
    required this.onOpen,
  });

  final CoreHistoryPerson person;
  final String? avatar;
  final bool autofocus;
  final VoidCallback onOpen;

  /// The time today, the day this year, else with the year.
  static String _when(BuildContext context, int ms) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final t = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = Services.read(context).clock();
    return switch (t) {
      _ when historyDay(ms) == historyDay(now.millisecondsSinceEpoch) =>
        DateFormat.Hm(locale),
      _ when t.year == now.year => DateFormat.MMMd(locale),
      _ => DateFormat.yMMMd(locale),
    }.format(t);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final p = person;
    final name = p.displayName.isEmpty ? p.login : p.displayName;
    final date = _when(context, p.lastMs);
    final count = l.twitchHistoryLines(p.lines);
    final last = p.lastText.isEmpty
        ? l.twitchChatMessageDeleted
        : p.lastOwn
        ? l.twitchHistoryLastOwn(p.lastText)
        : p.lastText;
    final stacked = MediaQuery.textScalerOf(context).scale(1) >= _kStacked;
    return HistoryRow(
      key: ValueKey('twitch-history-person-${p.login}'),
      label: '$name, $count, $last, $date',
      autofocus: autofocus && d.isTv,
      onActivate: onOpen,
      builder: (context, ink) {
        final small = TextStyle(
          fontSize: d.type.caption,
          color: ink ?? KColors.textSecondary,
        );
        return Row(
          children: [
            TwitchAccountAvatar(
              login: p.login,
              name: name,
              url: avatar,
              size: d.isTv ? 48 : 40,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: stacked ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: d.type.body,
                      fontWeight: FontWeight.w600,
                      color: ink ?? KColors.textPrimary,
                    ),
                  ),
                  Text(
                    last,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                  Text(
                    [
                      if (name.toLowerCase() != p.login.toLowerCase())
                        '@${p.login}',
                      count,
                      if (stacked) date,
                    ].join(' · '),
                    maxLines: stacked ? 3 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                ],
              ),
            ),
            if (!stacked) ...[
              const SizedBox(width: 12),
              Text(date, style: small),
            ],
          ],
        );
      },
    );
  }
}

/// Asked once: may the conversations go to the user's other devices.
class _SyncQuestion extends StatelessWidget {
  const _SyncQuestion({required this.onAnswer});
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    return Padding(
      key: const ValueKey('twitch-history-sync-question'),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: KPanel(
        borderRadius: BorderRadius.circular(d.panelRadius * .75),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // As wide as the list below.
            const SizedBox(width: double.infinity),
            Text(
              l.twitchHistorySyncAsk,
              style: TextStyle(
                fontSize: d.type.body,
                fontWeight: FontWeight.w600,
                color: KColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              l.twitchHistorySyncHint,
              style: TextStyle(
                fontSize: d.type.caption,
                color: KColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                KButton(
                  key: const ValueKey('twitch-history-sync-yes'),
                  label: l.twitchHistorySyncYes,
                  primary: true,
                  onPressed: () => onAnswer(true),
                ),
                KButton(
                  key: const ValueKey('twitch-history-sync-no'),
                  label: l.twitchHistorySyncNo,
                  onPressed: () => onAnswer(false),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
