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
    _loading = true;
    try {
      final people = await history.people(
        q,
        limit: q.isEmpty ? _peopleLimit : 5,
      );
      var lines = const <CoreHistoryLine>[];
      var recent = const <CoreHistoryLine>[];
      final limit = _lines.length > kHistoryPage ? _lines.length : kHistoryPage;
      if (q.isNotEmpty) {
        lines = await history.search(q, limit: limit);
        final known = {for (final l in lines) l.id};
        recent = [
          for (final l in await history.searchRecent(q, limit: kHistoryPage))
            if (!known.contains(l.id)) l,
        ];
      }
      if (!mounted || turn != _turn) return;
      setState(() {
        _people = people;
        _lines = lines;
        _recent = recent;
        _more = q.isEmpty
            ? people.length >= _peopleLimit
            : lines.length >= limit;
        _failed = false;
      });
    } catch (e) {
      debugPrint('Chat history: $e');
      if (!mounted || turn != _turn) return;
      setState(() => _failed = true);
    } finally {
      if (turn == _turn) _loading = false;
    }
    if (mounted) watchHistory();
  }

  /// The next page, when the end of the list is near.
  Future<void> _next() async {
    if (_loading || !_more || !mounted) return;
    if (_query.isEmpty) {
      _peopleLimit += kHistoryPage;
      return _load();
    }
    final turn = ++_turn;
    _loading = true;
    try {
      final next = await history.search(_query, before: _lines.last.cursor);
      if (!mounted || turn != _turn) return;
      setState(() {
        _lines = [..._lines, ...next];
        _more = next.length >= kHistoryPage;
      });
    } catch (e) {
      debugPrint('Chat history: $e');
      if (mounted && turn == _turn) setState(() => _more = false);
    } finally {
      if (turn == _turn) _loading = false;
    }
  }

  void _search(String q) {
    if (q == _query) return;
    setState(() {
      _query = q;
      _people = null;
      _lines = const [];
      _recent = const [];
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

  List<Widget> _rows(BuildContext context) {
    final l = context.l10n;
    final people = _people!;
    List<CoreHistoryLine> shown(List<CoreHistoryLine> lines) => [
      for (final line in lines)
        if (!_hidden.contains(line.id)) line,
    ];
    final kept = shown(_lines);
    final recent = shown(_recent);
    List<Widget> grouped(List<CoreHistoryLine> lines) => [
      for (final g in groupHistory(lines)) ...[
        HistoryDayHeader(channel: g.channel, day: g.day),
        for (final line in g.lines)
          HistoryLineRow(
            line: line,
            history: history,
            onActivate: () => _open(line),
          ),
      ],
    ];
    return [
      if (_query.isEmpty && _askSync)
        _SyncQuestion(onAnswer: (on) => unawaited(_answerSync(on))),
      if (_query.isNotEmpty && people.isNotEmpty)
        _SectionTitle(l.twitchHistoryPeople),
      for (final (i, p) in people.indexed)
        _PersonRow(person: p, autofocus: _query.isEmpty && i == 0),
      if (kept.isNotEmpty) ...[
        _SectionTitle(l.twitchHistoryTitle),
        ...grouped(kept),
      ],
      if (recent.isNotEmpty) ...[
        _SectionTitle(
          l.twitchHistoryRecent,
          subtitle: l.twitchHistoryRecentHint,
        ),
        ...grouped(recent),
      ],
    ];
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
          : null,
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
    return ListView.builder(
      key: const ValueKey('twitch-history-list'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: historyListPadding(context),
      itemCount: rows.length,
      itemBuilder: (context, i) {
        if (_more && i >= rows.length - kHistoryAhead) {
          scheduleMicrotask(_next);
        }
        return HistoryWidth(child: rows[i]);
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

class _PersonRow extends StatelessWidget {
  const _PersonRow({required this.person, required this.autofocus});

  final CoreHistoryPerson person;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final p = person;
    final name = p.displayName.isEmpty ? p.login : p.displayName;
    final date = DateFormat.yMMMd(
      Localizations.localeOf(context).toLanguageTag(),
    ).format(DateTime.fromMillisecondsSinceEpoch(p.lastMs));
    final count = l.twitchHistoryLines(p.lines);
    return HistoryRow(
      key: ValueKey('twitch-history-person-${p.login}'),
      label: '$name, $count, $date',
      autofocus: autofocus && d.isTv,
      onActivate: () => openTwitchTalk(context, (
        userId: p.userId,
        login: p.login,
        name: name,
      )),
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
              url: null,
              size: d.isTv ? 48 : 40,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: d.type.body,
                      fontWeight: FontWeight.w600,
                      color: ink ?? KColors.textPrimary,
                    ),
                  ),
                  Text(
                    name.toLowerCase() == p.login.toLowerCase()
                        ? count
                        : '@${p.login} · $count',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(date, style: small),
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
