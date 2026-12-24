// SPDX-License-Identifier: MPL-2.0
//
// [TwitchHistory] in memory (TWI-053): the demo's conversations and the
// widget tests. All people and lines are made up.

import 'package:pa_core/pa_core.dart';

import '../twitch/twitch_history.dart';

/// A line of the fake: [person] is who the conversation is with.
class FakeHistoryLine {
  const FakeHistoryLine(this.person, this.line);
  final String person;
  final CoreHistoryLine line;
}

class FakeTwitchHistory implements TwitchHistory {
  FakeTwitchHistory({
    List<FakeHistoryLine> lines = const [],
    this.recent = const [],
    this.keep = true,
    this.sync,
    this.recentMb = 1024,
    this.bytes,
    this.recentBytes = 0,
    this.cloud = const CoreHistorySync(
      enabled: false,
      readOnly: false,
      holds: false,
      deleting: false,
    ),
    this.folder = const CoreHistorySync(
      enabled: false,
      readOnly: false,
      holds: false,
      deleting: false,
    ),
    this.recordError,
  }) : lines = [...lines];

  /// Three made-up people on two channels.
  factory FakeTwitchHistory.demo({required DateTime now}) {
    final h = FakeTwitchHistory(recentBytes: 38 * 1000 * 1000);
    void say(
      String person,
      String text, {
      required Duration ago,
      bool own = false,
      String channel = 'pixelheron',
      String? to,
    }) {
      h.add(
        person,
        text,
        at: now.subtract(ago),
        own: own,
        channel: channel,
        replyText: to,
      );
    }

    say(
      'moss_lantern',
      '@you did you finish the lighthouse level?',
      ago: const Duration(days: 9, hours: 1),
    );
    say(
      'moss_lantern',
      'last night, the bridge took me an hour',
      ago: const Duration(days: 9, minutes: 58),
      own: true,
      to: 'did you finish the lighthouse level?',
    );
    say(
      'quiet_comet',
      '@you which keyboard is that?',
      ago: const Duration(days: 2),
      channel: 'lunaforge',
    );
    say(
      'quiet_comet',
      'an old one, I only changed the switches',
      ago: const Duration(days: 2) - const Duration(minutes: 1),
      own: true,
      channel: 'lunaforge',
    );
    say(
      'moss_lantern',
      '@you same time tomorrow?',
      ago: const Duration(hours: 5),
    );
    say(
      'moss_lantern',
      'sure, after the stream',
      ago: const Duration(hours: 5) - const Duration(minutes: 2),
      own: true,
      to: 'same time tomorrow?',
    );
    return h;
  }

  /// The conversations, the oldest first.
  final List<FakeHistoryLine> lines;

  /// The chat of the last day.
  List<CoreHistoryLine> recent;
  bool keep;
  bool? sync;
  int recentMb;

  /// Size on disk; null: from the number of lines.
  int? bytes;
  int recentBytes;
  CoreHistorySync cloud;
  CoreHistorySync folder;
  String? recordError;

  /// Every reading call fails with this.
  Object? failure;

  /// Reading calls wait for this.
  Future<void>? gate;

  /// Called when [talk] has read its lines.
  void Function()? onTalk;

  /// Deleting fails with this.
  Object? forgetFailure;

  /// Every reading call, as `what:query`.
  final calls = <String>[];

  /// How long a reading call takes, by its name.
  final slow = <String, Duration>{};

  /// What was deleted: `scope:login or id`.
  final forgotten = <String>[];

  /// The profile of each of [forgotten]; empty: the active one.
  final forgottenIn = <String>[];

  @override
  int revision = 1;

  /// Adds a line [person] or, with [own], the user wrote.
  CoreHistoryLine add(
    String person,
    String text, {
    required DateTime at,
    bool own = false,
    String channel = 'pixelheron',
    String? replyText,
    bool deleted = false,
    String? vodId,
    int? vodOffsetMs,
    List<CoreChatFragment>? fragments,
  }) {
    final n = lines.length + 1;
    final line = CoreHistoryLine(
      cursor: n,
      id: 'line-$n',
      tsMs: at.millisecondsSinceEpoch,
      channelId: 'c-$channel',
      channel: channel,
      userId: own ? 'u-you' : 'u-$person',
      login: own ? 'you' : person,
      displayName: own ? 'You' : person,
      own: own,
      fragments:
          fragments ??
          (deleted ? const [] : [CoreChatFragment(text: text, overlay: false)]),
      isAction: false,
      deleted: deleted,
      replyId: replyText == null ? null : 'line-parent-$n',
      replyLogin: replyText == null ? null : (own ? person : 'you'),
      replyName: replyText == null ? null : (own ? person : 'You'),
      replyText: replyText,
      vodId: vodId,
      vodOffsetMs: vodOffsetMs,
    );
    lines.add(FakeHistoryLine(person, line));
    revision++;
    return line;
  }

  Future<void> _read(String call, [String query = '']) async {
    calls.add('$call:$query');
    await gate;
    if (slow[call] case final d?) await Future<void>.delayed(d);
    if (failure case final f?) throw f;
  }

  int _id(String login) => login.codeUnits.fold(7, (a, c) => a * 31 + c);

  List<CoreHistoryPerson> get _people {
    final by = <String, List<CoreHistoryLine>>{};
    for (final l in lines) {
      (by[l.person] ??= []).add(l.line);
    }
    return [
      for (final e in by.entries)
        CoreHistoryPerson(
          id: _id(e.key),
          userId: 'u-${e.key}',
          login: e.key,
          displayName: e.key,
          lines: e.value.length,
          lastMs: e.value.last.tsMs,
          lastText: e.value.last.fragments.map((f) => f.text).join(),
          lastOwn: e.value.last.own,
        ),
    ]..sort((a, b) => b.lastMs.compareTo(a.lastMs));
  }

  @override
  Future<void> open() async {}

  @override
  Future<int> accountLines(String id) async {
    await _read('account', id);
    return lines.length;
  }

  @override
  Future<List<CoreHistoryPerson>> people(String query, {int limit = 50}) async {
    await _read('people', query);
    final q = query.toLowerCase().replaceFirst('@', '').trim();
    return _people.where((p) => p.login.startsWith(q)).take(limit).toList();
  }

  @override
  Future<CoreHistoryPerson?> person({
    String userId = '',
    String login = '',
  }) async {
    await _read('person', login);
    return _people
        .where((p) => p.userId == userId || p.login == login)
        .firstOrNull;
  }

  List<CoreHistoryLine> _page(
    Iterable<CoreHistoryLine> found,
    int? before,
    int limit,
  ) => found
      .where((l) => before == null || l.cursor < before)
      .take(limit)
      .toList();

  Iterable<CoreHistoryLine> _of(int? person) => lines.reversed
      .where((l) => person == null || _id(l.person) == person)
      .map((l) => l.line);

  static bool _matches(CoreHistoryLine l, String query) {
    final text = '${l.login} ${l.fragments.map((f) => f.text).join()}'
        .toLowerCase();
    final words = query.toLowerCase().split(RegExp(r'[\s@]+'));
    return words.any((w) => w.isNotEmpty) && words.every(text.contains);
  }

  @override
  Future<List<CoreHistoryLine>> talk(
    int person, {
    int? before,
    int limit = 60,
  }) async {
    await _read('talk');
    final page = _page(_of(person), before, limit);
    // Read already; what comes from here on is not in the answer.
    onTalk?.call();
    return page;
  }

  @override
  Future<List<CoreHistoryLine>> search(
    String query, {
    int? person,
    int? before,
    int limit = 60,
  }) async {
    await _read('search', query);
    return _page(_of(person).where((l) => _matches(l, query)), before, limit);
  }

  @override
  Future<List<CoreHistoryLine>> searchRecent(
    String query, {
    int? before,
    int limit = 60,
  }) async {
    await _read('recent', query);
    return _page(recent.where((l) => _matches(l, query)), before, limit);
  }

  @override
  Future<CoreChatImage?> image(String key) async => null;

  @override
  Future<void> forget(
    CoreForgetScope scope, {
    String id = '',
    String login = '',
    String profile = '',
  }) async {
    if (forgetFailure case final f?) throw f;
    forgotten.add('${scope.name}:${login.isEmpty ? id : login}');
    forgottenIn.add(profile);
    switch (scope) {
      case CoreForgetScope.all || CoreForgetScope.account:
        lines.clear();
        recent = const [];
        recentBytes = 0;
      case CoreForgetScope.person:
        lines.removeWhere((l) => l.person == login);
      case CoreForgetScope.channel:
        lines.removeWhere((l) => l.line.channel == login);
      case CoreForgetScope.message:
        lines.removeWhere((l) => l.line.id == id);
    }
    revision++;
  }

  @override
  Future<CoreHistoryStatus> status() async {
    await _read('status');
    return CoreHistoryStatus(
      keep: keep,
      sync_: sync,
      recentMb: recentMb,
      lines: lines.length,
      bytes: bytes ?? lines.length * 400,
      recentBytes: recentBytes,
      cloud: cloud,
      folder: folder,
      recordError: recordError,
    );
  }

  @override
  Future<void> setKeep(bool keep) async {
    this.keep = keep;
    revision++;
  }

  @override
  Future<void> setSync(bool sync) async {
    this.sync = sync;
    revision++;
  }

  @override
  Future<void> setRecentMb(int mb) async {
    recentMb = mb;
    if (mb == 0) recentBytes = 0;
    revision++;
  }

  @override
  Future<CoreChatHistory?> recorder() async => null;

  @override
  void dispose() {}
}
