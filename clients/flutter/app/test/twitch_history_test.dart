// SPDX-License-Identifier: MPL-2.0
//
// TWI-053: the history of the Twitch chat — people, search grouped by
// channel and day, a whole conversation, its entries in the chat, the
// settings, deleting with an honest question, every state, the keyboard
// and the remote, and the way back to the moment of the recording. The
// core is a fake; all names and lines are made up.

import 'dart:async';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/fakes/fake_twitch_history.dart';
import 'package:kinolune/features/twitch/chat/chat_host.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/replay_feed.dart';
import 'package:kinolune/features/twitch/history/history_page.dart';
import 'package:kinolune/features/twitch/history/history_settings_page.dart';
import 'package:kinolune/features/twitch/history/history_talk.dart';
import 'package:kinolune/features/twitch/history/history_widgets.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_saved_player.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart' show Section;
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/twitch/chat_moment.dart';
import 'package:kinolune/twitch/history_pending.dart';
import 'package:kinolune/twitch/twitch_archive.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/widgets/focusable.dart' show KButton;
import 'package:kinolune/widgets/k_window.dart';
import 'package:kinolune/widgets/moon.dart' show MoonPage;
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

Finder _k(String key) => find.byKey(ValueKey(key));

Finder _text(String text) => find.textContaining(text, findRichText: true);

/// Where the focus is: the key of the nearest keyed widget around it.
bool _focusIn(WidgetTester t, String key) {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  var found = focused.widget.key == ValueKey(key);
  focused.visitAncestorElements((e) {
    found = found || e.widget.key == ValueKey(key);
    return !found;
  });
  return found;
}

Future<AppServices> _services(
  FakeTwitchHistory history, {
  TwitchBackend? twitch,
  TwitchArchive? archive,
}) => demoServices(
  twitch: twitch ?? FakeTwitchBackend.demo(now: demoNow),
  twitchHistory: history,
  twitchArchive: archive,
);

Future<void> _pump(
  WidgetTester t,
  AppServices services,
  Widget home, {
  FormFactor ff = FormFactor.phone,
  Locale locale = const Locale('en'),
  double textScale = 1,
  Size? size,
}) async {
  setSurface(
    t,
    size ??
        switch (ff) {
          FormFactor.phone => const Size(390, 844),
          FormFactor.desktop => const Size(1280, 800),
          FormFactor.tv => const Size(960, 540),
        },
  );
  addTearDown(() => t.pumpWidget(const SizedBox()));
  await t.pumpWidget(
    Services(
      services: services,
      child: FormFactorScope(
        formFactor: ff,
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          theme: buildKinoluneTheme(ff),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: home,
        ),
      ),
    ),
  );
  await settle(t);
}

Future<void> _type(WidgetTester t, String field, String text) async {
  await t.enterText(
    find.descendant(of: _k(field), matching: find.byType(TextField)),
    text,
  );
  await settle(t, 6);
}

FakeTwitchHistory _demo() => FakeTwitchHistory.demo(now: demoNow);

const TalkWith _moss = (
  userId: 'u-moss_lantern',
  login: 'moss_lantern',
  name: 'moss_lantern',
);

/// A recording of [channel] from [from] on.
TwitchSavedFile _recording(
  String channel,
  DateTime from, {
  Duration length = const Duration(hours: 3),
}) => TwitchSavedFile(
  assetId: 1,
  kind: TwitchSavedKind.recording,
  userId: 'c-$channel',
  login: channel,
  title: 'Evening stream',
  path: '/media/twitch/evening.mp4',
  streamId: '900',
  recordedAt: from,
  duration: length,
);

TwitchVideo _vod(String id, DateTime from, {Duration? length}) => TwitchVideo(
  id: id,
  userId: 'c-pixelheron',
  login: 'pixelheron',
  displayName: 'PixelHeron',
  title: 'Evening stream',
  publishedAt: from,
  duration: length ?? const Duration(hours: 3),
);

/// Twitch that does not answer the first time.
class _Shaky extends FakeTwitchBackend {
  _Shaky(List<TwitchVideo> videos) : super(now: demoNow, videos: videos);
  var _asked = 0;

  @override
  Future<List<TwitchVideo>> videos(
    String userId, {
    TwitchVideoType? type,
    int limit = 20,
    TwitchVideoSort sort = TwitchVideoSort.time,
  }) {
    if (_asked++ == 0) throw const FormatException('no network');
    return super.videos(userId, type: type, limit: limit, sort: sort);
  }
}

void main() {
  setUpAll(loadAppFonts);

  group('people and search', () {
    testWidgets('people, the last conversation first', (t) async {
      await _pump(t, await _services(_demo()), const TwitchHistoryScreen());
      final moss = t.getTopLeft(_k('twitch-history-person-moss_lantern')).dy;
      final comet = t.getTopLeft(_k('twitch-history-person-quiet_comet')).dy;
      expect(moss, lessThan(comet));
      expect(find.text(en.twitchHistoryLines(4)), findsOne);
    });

    testWidgets('a word: lines by channel and day, recent chat apart', (
      t,
    ) async {
      final h = _demo();
      final day = demoNow.subtract(const Duration(days: 3));
      h
        ..add('moss_lantern', 'the harbour map', at: day)
        ..add(
          'moss_lantern',
          'harbour again',
          at: day.add(const Duration(minutes: 1)),
          channel: 'lunaforge',
        );
      final other = FakeTwitchHistory();
      h.recent = [
        other.add('tin_whistle', 'harbour at night', at: demoNow),
        // Kept as a conversation too: shown once.
        h.lines.last.line,
      ];
      await _pump(t, await _services(h), const TwitchHistoryScreen());
      await _type(t, 'twitch-history-search', 'harbour');
      expect(find.byType(HistoryDayHeader), findsNWidgets(3));
      final headers = t
          .widgetList<HistoryDayHeader>(find.byType(HistoryDayHeader))
          .map((w) => w.channel);
      expect(headers, ['lunaforge', 'pixelheron', 'pixelheron']);
      expect(find.byType(HistoryLineRow), findsNWidgets(3));
      expect(find.text(en.twitchHistoryRecent), findsOne);
      expect(find.text(en.twitchHistoryRecentHint), findsOne);
      expect(_text('lighthouse'), findsNothing);
    });

    testWidgets('a nick: the person, then what they said', (t) async {
      await _pump(t, await _services(_demo()), const TwitchHistoryScreen());
      await _type(t, 'twitch-history-search', '@quiet');
      expect(find.text(en.twitchHistoryPeople), findsOne);
      expect(_k('twitch-history-person-quiet_comet'), findsOne);
      expect(_k('twitch-history-person-moss_lantern'), findsNothing);
      expect(_text('which keyboard is that?'), findsOne);
    });

    testWidgets('nothing found, then cleared', (t) async {
      await _pump(t, await _services(_demo()), const TwitchHistoryScreen());
      await _type(t, 'twitch-history-search', 'zeppelin');
      expect(_k('twitch-history-nothing'), findsOne);
      await t.tap(_k('twitch-history-search-clear'));
      await settle(t);
      expect(_k('twitch-history-person-moss_lantern'), findsOne);
    });

    testWidgets('more pages come while scrolling', (t) async {
      final h = FakeTwitchHistory();
      for (var i = 0; i < 150; i++) {
        h.add(
          'moss_lantern',
          'line $i about foxes',
          at: demoNow.subtract(Duration(minutes: 150 - i)),
        );
      }
      await _pump(t, await _services(h), const TwitchHistoryScreen());
      await _type(t, 'twitch-history-search', 'foxes');
      final oldest = _text('line 0 about foxes');
      expect(oldest, findsNothing);
      await t.scrollUntilVisible(
        oldest,
        600,
        scrollable: find.descendant(
          of: _k('twitch-history-list'),
          matching: find.byType(Scrollable),
        ),
        maxScrolls: 80,
      );
      expect(oldest, findsOne);
    });

    testWidgets('typing on gives up the older searches', (t) async {
      final h = _demo()..slow['people'] = const Duration(milliseconds: 700);
      await _pump(t, await _services(h), const TwitchHistoryScreen());
      h.calls.clear();
      final field = find.descendant(
        of: _k('twitch-history-search'),
        matching: find.byType(TextField),
      );
      for (final q in ['b', 'br', 'bri', 'brid']) {
        await t.enterText(field, q);
        await t.pump(const Duration(milliseconds: 300));
      }
      await settle(t, 20);
      expect(h.calls.where((c) => c.startsWith('recent:')), ['recent:brid']);
      expect(_text('the bridge took me an hour'), findsOne);
    });

    testWidgets('a page of conversations does not push the recent chat away', (
      t,
    ) async {
      final h = FakeTwitchHistory();
      for (var i = 0; i < 150; i++) {
        h.add(
          'moss_lantern',
          'kept $i foxes',
          at: demoNow.subtract(Duration(minutes: 400 - i)),
        );
      }
      final other = FakeTwitchHistory();
      for (var i = 0; i < 100; i++) {
        other.add(
          'tin_whistle',
          'recent $i foxes',
          at: demoNow.subtract(Duration(minutes: 100 - i)),
        );
      }
      h.recent = [
        for (final (i, l) in other.lines.reversed.indexed)
          CoreHistoryLine(
            cursor: 1000 - i,
            id: 'recent-${l.line.id}',
            tsMs: l.line.tsMs,
            channelId: l.line.channelId,
            channel: l.line.channel,
            userId: l.line.userId,
            login: l.line.login,
            displayName: l.line.displayName,
            own: false,
            fragments: l.line.fragments,
            isAction: false,
            deleted: false,
          ),
      ];
      await _pump(t, await _services(h), const TwitchHistoryScreen());
      await _type(t, 'twitch-history-search', 'foxes');
      final list = find.descendant(
        of: _k('twitch-history-list'),
        matching: find.byType(Scrollable),
      );
      Future<void> to(Finder f) async {
        await t.scrollUntilVisible(f, 300, scrollable: list, maxScrolls: 200);
        await settle(t, 3);
      }

      // Down to the last line of both sections: nothing goes missing, and
      // what is on the screen stays on it.
      await to(_text('recent 60 foxes'));
      expect(_text('recent 60 foxes'), findsOne);
      await to(_text('recent 0 foxes'));
      expect(_text('recent 0 foxes'), findsOne);
      expect(h.calls.where((c) => c.startsWith('search:')), hasLength(1));
      // More conversations by hand.
      await t.scrollUntilVisible(
        _k('twitch-history-kept-more'),
        -300,
        scrollable: list,
        maxScrolls: 200,
      );
      expect(_text('kept 90 foxes'), findsOne);
      expect(_text('kept 89 foxes'), findsNothing);
      await t.ensureVisible(_k('twitch-history-kept-more'));
      await settle(t, 3);
      await t.tap(_k('twitch-history-kept-more'));
      await settle(t);
      await to(_text('kept 89 foxes'));
      expect(_text('kept 89 foxes'), findsOne);
    });

    testWidgets('a page that fails can be asked for again', (t) async {
      final h = FakeTwitchHistory();
      for (var i = 0; i < 90; i++) {
        h.add(
          'moss_lantern',
          'line $i about foxes',
          at: demoNow.subtract(Duration(minutes: 90 - i)),
        );
      }
      for (final (page, list, search) in [
        (
          const TwitchHistoryScreen() as Widget,
          'twitch-history-list',
          'twitch-history-search',
        ),
        (const TwitchTalkScreen(who: _moss), 'twitch-talk-list', null),
      ]) {
        await t.pumpWidget(const SizedBox());
        h.failure = null;
        await _pump(t, await _services(h), page);
        if (search != null) await _type(t, search, 'foxes');
        h.failure = StateError('busy');
        final scroll = find.descendant(
          of: _k(list),
          matching: find.byType(Scrollable),
        );
        final failed = _k('twitch-history-more-failed');
        await t.scrollUntilVisible(
          failed,
          300,
          scrollable: scroll,
          maxScrolls: 80,
        );
        await settle(t, 3);
        h.failure = null;
        await t.tap(failed);
        await settle(t);
        expect(failed, findsNothing);
        await t.scrollUntilVisible(
          _text('line 0 about foxes'),
          300,
          scrollable: scroll,
          maxScrolls: 80,
        );
      }
    });

    testWidgets('people: a picture, the last words, the day', (t) async {
      await _pump(t, await _services(_demo()), const TwitchHistoryScreen());
      final row = _k('twitch-history-person-moss_lantern');
      expect(
        find.descendant(
          of: row,
          matching: find.text(
            en.twitchHistoryLastOwn('sure, after the stream'),
          ),
        ),
        findsOne,
      );
      expect(
        t.getSemantics(row).label,
        contains('sure, after the stream, 15:02'),
      );
      expect(find.text('Nov 12'), findsOne);
    });

    testWidgets('a new message shows up on the open page', (t) async {
      final h = _demo();
      await _pump(t, await _services(h), const TwitchHistoryScreen());
      expect(_k('twitch-history-person-tin_whistle'), findsNothing);
      h.add('tin_whistle', '@you hello', at: demoNow);
      await t.pump(kHistoryPoll);
      await settle(t);
      expect(_k('twitch-history-person-tin_whistle'), findsOne);
    });
  });

  group('states', () {
    testWidgets('loading, then the list', (t) async {
      final gate = Completer<void>();
      final h = _demo()..gate = gate.future;
      await _pump(t, await _services(h), const TwitchHistoryScreen());
      expect(_k('twitch-history-loading'), findsOne);
      gate.complete();
      await settle(t);
      expect(_k('twitch-history-loading'), findsNothing);
      expect(_k('twitch-history-list'), findsOne);
    });

    for (final (name, page) in [
      ('people', const TwitchHistoryScreen() as Widget),
      ('conversation', const TwitchTalkScreen(who: _moss)),
      ('settings', const TwitchHistorySettings()),
    ]) {
      testWidgets('an error with «Try again»: $name', (t) async {
        final h = _demo()..failure = StateError('disk');
        await _pump(t, await _services(h), page);
        expect(_k('twitch-history-error'), findsOne);
        // Not a word of the technical reason.
        expect(_text('disk'), findsNothing);
        h.failure = null;
        await t.tap(_k('twitch-history-retry'));
        await settle(t);
        expect(_k('twitch-history-error'), findsNothing);
        expect(_k('twitch-history-loading'), findsNothing);
      });
    }

    testWidgets('a refresh that fails leaves the page readable', (t) async {
      for (final (page, words) in [
        (const TwitchHistoryScreen() as Widget, 'moss_lantern'),
        (const TwitchTalkScreen(who: _moss), 'sure, after the stream'),
      ]) {
        await t.pumpWidget(const SizedBox());
        final h = _demo();
        await _pump(t, await _services(h), page);
        h
          ..failure = StateError('busy')
          ..add('moss_lantern', 'one more thing', at: demoNow);
        await t.pump(kHistoryPoll);
        await settle(t);
        expect(_k('twitch-history-error'), findsNothing);
        expect(_text(words), findsAtLeast(1));
        // It tries again by itself.
        h.failure = null;
        await t.pump(kHistoryPoll);
        await settle(t);
        expect(_text('one more thing'), findsOne);
      }
    });

    testWidgets('empty: signed in, signed out, switched off', (t) async {
      await _pump(
        t,
        await _services(FakeTwitchHistory()),
        const TwitchHistoryScreen(),
      );
      expect(find.text(en.twitchHistoryEmptyHint), findsOne);
      expect(_k('twitch-history-sign-in'), findsNothing);

      await t.pumpWidget(const SizedBox());
      await _pump(
        t,
        await _services(
          FakeTwitchHistory(),
          twitch: FakeTwitchBackend(now: demoNow, signedIn: false),
        ),
        const TwitchHistoryScreen(),
      );
      expect(find.text(en.twitchHistoryEmptySignIn), findsOne);
      expect(_k('twitch-history-sign-in'), findsOne);

      await t.pumpWidget(const SizedBox());
      await _pump(
        t,
        await _services(FakeTwitchHistory(keep: false)),
        const TwitchHistoryScreen(),
      );
      expect(_k('twitch-history-off'), findsOne);
      await t.tap(_k('twitch-history-open-settings'));
      await settle(t);
      expect(_k('twitch-history-settings-page'), findsOne);
    });

    testWidgets('a person without a conversation', (t) async {
      await _pump(
        t,
        await _services(_demo()),
        const TwitchTalkScreen(
          who: (userId: 'x', login: 'nobody_here', name: 'nobody_here'),
        ),
      );
      expect(find.text(en.twitchHistoryTalkEmpty('nobody_here')), findsOne);
      expect(_k('twitch-talk-delete'), findsNothing);
      expect(_k('twitch-talk-search'), findsNothing);
    });
  });

  group('conversation', () {
    testWidgets('both sides, days, the newest at the bottom', (t) async {
      await _pump(
        t,
        await _services(_demo()),
        const TwitchTalkScreen(who: _moss),
      );
      final first = t.getTopLeft(_text('did you finish the lighthouse').first);
      final last = t.getTopLeft(_text('sure, after the stream'));
      expect(first.dy, lessThan(last.dy));
      expect(find.byType(HistoryDayHeader), findsNWidgets(2));
      expect(_text('keyboard'), findsNothing);
      // The answer carries what it answers.
      expect(_text('same time tomorrow?'), findsNWidgets(2));
    });

    testWidgets('a message that comes while it is read', (t) async {
      final h = _demo();
      h.onTalk = () {
        h.onTalk = null;
        h.add('moss_lantern', 'just in time', at: demoNow);
      };
      await _pump(t, await _services(h), const TwitchTalkScreen(who: _moss));
      expect(_text('just in time'), findsNothing);
      await t.pump(kHistoryPoll);
      await settle(t);
      expect(_text('just in time'), findsOne);
    });

    testWidgets('deleted by another device under a search', (t) async {
      final h = _demo();
      await _pump(t, await _services(h), const TwitchTalkScreen(who: _moss));
      await _type(t, 'twitch-talk-search', 'bridge');
      await h.forget(CoreForgetScope.person, login: 'moss_lantern');
      await t.pump(kHistoryPoll);
      await settle(t);
      expect(_k('twitch-talk-empty'), findsOne);
      expect(_k('twitch-history-nothing'), findsNothing);
    });

    testWidgets('a screen reader hears whom a message answers', (t) async {
      await _pump(
        t,
        await _services(_demo()),
        const TwitchTalkScreen(who: _moss),
      );
      expect(
        t.getSemantics(_k('twitch-history-line-line-6')).label,
        'You, ${en.twitchChatReplyingTo('moss_lantern')}: '
        'same time tomorrow?, sure, after the stream, 15:02',
      );
    });

    testWidgets('two presses are one question', (t) async {
      final h = _demo()..slow['status'] = const Duration(milliseconds: 1100);
      await _pump(t, await _services(h), const TwitchTalkScreen(who: _moss));
      await t.tap(_k('twitch-talk-delete'));
      await t.tap(_k('twitch-talk-delete'), warnIfMissed: false);
      await settle(t, 5);
      final dialog = _k('twitch-history-forget-dialog');
      expect(dialog, findsOne);
      // Not before it says where it goes from.
      final yes = _k('twitch-history-forget-confirm');
      expect(t.widget<KButton>(yes).onPressed, isNull);
      await settle(t);
      expect(find.text(en.twitchHistoryDeleteWhereHere), findsOne);
      await t.tap(yes);
      await settle(t, 20);
      expect(dialog, findsNothing);
      expect(h.forgotten, ['person:moss_lantern']);
    });

    testWidgets('a word inside it', (t) async {
      await _pump(
        t,
        await _services(_demo()),
        const TwitchTalkScreen(who: _moss),
      );
      await _type(t, 'twitch-talk-search', 'bridge');
      expect(find.byType(HistoryLineRow), findsOne);
      await _type(t, 'twitch-talk-search', 'keyboard');
      expect(_k('twitch-history-nothing'), findsOne);
    });

    testWidgets('a line a moderator deleted keeps no text', (t) async {
      final h = FakeTwitchHistory()
        ..add('moss_lantern', 'gone words', at: demoNow, deleted: true);
      await _pump(t, await _services(h), const TwitchTalkScreen(who: _moss));
      expect(_text(en.twitchChatMessageDeleted), findsOne);
      expect(_text('gone words'), findsNothing);
    });

    testWidgets('one message: deleted, or back with «Undo»', (t) async {
      final h = _demo();
      await _pump(t, await _services(h), const TwitchTalkScreen(who: _moss));
      final line = _text('sure, after the stream');
      Future<void> delete() async {
        await t.tap(line);
        await settle(t);
        await t.tap(_k('twitch-history-delete-message'));
        await settle(t);
        expect(line, findsNothing);
      }

      await delete();
      await t.tap(find.text(en.commonUndo));
      await settle(t);
      expect(line, findsOne);
      expect(h.forgotten, isEmpty);

      await delete();
      await t.pump(const Duration(seconds: 12));
      await settle(t);
      expect(h.forgotten, ['message:line-6']);
      expect(line, findsNothing);
    });

    testWidgets('deleting it asks first and says what goes', (t) async {
      final h = _demo()..sync = false;
      final services = await _services(h);
      await _pump(t, services, const TwitchHistoryScreen());
      await t.tap(_k('twitch-history-person-moss_lantern'));
      await settle(t);
      await t.tap(_k('twitch-talk-delete'));
      await settle(t);
      expect(
        find.text(en.twitchHistoryDeleteTalkAsk('moss_lantern')),
        findsOne,
      );
      expect(
        find.text(en.twitchHistoryDeleteTalkWhat(en.twitchHistoryLines(4))),
        findsOne,
      );
      expect(find.text(en.twitchHistoryDeleteWhereHere), findsOne);
      await t.tap(_k('twitch-history-forget-cancel'));
      await settle(t);
      expect(h.forgotten, isEmpty);

      await t.tap(_k('twitch-talk-delete'));
      await settle(t);
      await t.tap(_k('twitch-history-forget-confirm'));
      // Gone from the list as soon as the page is closed.
      await settle(t, 8);
      expect(h.forgotten, ['person:moss_lantern']);
      expect(find.text(en.twitchHistoryDeletedHere), findsOne);
      expect(_k('twitch-history-person-moss_lantern'), findsNothing);
      expect(_k('twitch-history-person-quiet_comet'), findsOne);
    });
  });

  group('entries', () {
    ChatLine line({String user = 'moss_lantern', String? to}) => ChatLine(
      id: '$user-1',
      userId: 'u-$user',
      login: user,
      displayName: user,
      fragments: const [ChatFragment.text('hello there')],
      replyTo: to,
      replyParentId: to == null ? null : 'parent',
      replyParentLogin: to,
      replyParentBody: to == null ? null : 'anyone?',
      timeMs: demoNow.millisecondsSinceEpoch,
    );

    Future<FakeTwitchHistory> chat(
      WidgetTester t,
      ChatLine first, {
      bool history = true,
      FormFactor ff = FormFactor.phone,
    }) async {
      final feed = ManualChatFeed(
        channel: 'pixelheron',
        canSend: true,
        ownLogin: 'moon_watcher',
      );
      final h = _demo();
      final services = history
          ? await _services(h)
          : await demoServices(twitch: FakeTwitchBackend.demo(now: demoNow));
      await _pump(
        t,
        services,
        Scaffold(body: TwitchAppChatPanel(feed: feed)),
        ff: ff,
      );
      feed.add([LineAdded(first)]);
      await settle(t);
      return h;
    }

    testWidgets("from a viewer's card", (t) async {
      await chat(t, line());
      await t.tap(_text('hello there'));
      await settle(t);
      await t.tap(_k('twitch-viewer-history'));
      await settle(t);
      expect(_k('twitch-talk-page'), findsOne);
      expect(_text('sure, after the stream'), findsOne);
    });

    testWidgets('from the menu of a line', (t) async {
      await chat(t, line());
      await t.longPress(_text('hello there'));
      await settle(t);
      await t.tap(_k('twitch-chat-action-history'));
      await settle(t);
      expect(_k('twitch-talk-page'), findsOne);
    });

    for (final ff in FormFactor.values) {
      testWidgets('from a thread of replies, by keys on ${ff.name}', (t) async {
        // The user's own answer: the conversation is with the other one.
        await chat(
          t,
          line(user: 'moon_watcher', to: 'moss_lantern'),
          ff: ff,
        );
        await t.tap(_k('twitch-chat-reply-quote'));
        await settle(t);
        final button = _k('twitch-chat-thread-history');
        expect(button, findsOne);
        expect(
          find.descendant(
            of: button,
            matching: find.text(en.twitchHistoryWith('moss_lantern')),
          ),
          findsOne,
        );
        for (var i = 0; i < 6; i++) {
          if (_focusIn(t, 'twitch-chat-thread-history')) break;
          await pressKey(t, LogicalKeyboardKey.tab);
        }
        expect(_focusIn(t, 'twitch-chat-thread-history'), isTrue);
        await pressKey(t, LogicalKeyboardKey.enter);
        await settle(t);
        expect(_k('twitch-talk-page'), findsOne);
        expect(_k('twitch-chat-thread'), findsNothing);
      });
    }

    testWidgets('no entry without a history, nor to oneself', (t) async {
      await chat(t, line(), history: false);
      await t.tap(_text('hello there'));
      await settle(t);
      expect(_k('twitch-viewer-card'), findsOne);
      expect(_k('twitch-viewer-history'), findsNothing);

      await t.pumpWidget(const SizedBox());
      await chat(t, line(user: 'moon_watcher'));
      await t.tap(_text('hello there'));
      await settle(t);
      expect(_k('twitch-viewer-card'), findsOne);
      expect(_k('twitch-viewer-history'), findsNothing);
    });

    testWidgets('no entry to somebody the user never talked with', (t) async {
      await chat(t, line(user: 'never_met'));
      await t.tap(_text('hello there'));
      await settle(t);
      expect(_k('twitch-viewer-card'), findsOne);
      expect(_k('twitch-viewer-history'), findsNothing);
      await pressKey(t, LogicalKeyboardKey.escape);
      await settle(t);
      await t.longPress(_text('hello there'));
      await settle(t);
      expect(_k('twitch-chat-action-history'), findsNothing);
    });

    testWidgets('the chat of a recording: the note, and the other side', (
      t,
    ) async {
      final services = await _services(_demo());
      final me = services.twitch.account!.login;
      final feed = ReplayChatFeed(
        ManualReplaySource([ReplayLine(0, line(user: me, to: 'moss_lantern'))]),
      );
      await _pump(t, services, Scaffold(body: TwitchAppChatPanel(feed: feed)));
      feed.update(const Duration(seconds: 1));
      await settle(t);
      expect(find.text(en.twitchHistoryNote), findsOne);
      await t.longPress(_text('hello there'));
      await settle(t);
      expect(find.text(en.twitchHistoryWith('moss_lantern')), findsOne);
      await t.tap(_k('twitch-chat-action-history'));
      await settle(t);
      expect(_text('did you finish the lighthouse'), findsAtLeast(1));
      await t.pumpWidget(const SizedBox());
      feed.close();
    });

    testWidgets('the note comes once and can switch it off', (t) async {
      final h = await chat(t, line());
      expect(find.text(en.twitchHistoryNote), findsOne);
      await t.tap(_k('twitch-history-note-off'));
      await settle(t);
      expect(h.keep, isFalse);
      expect(_k('twitch-history-note'), findsNothing);
      expect(h.lines, isNotEmpty);
    });

    testWidgets('closed, the note does not come back', (t) async {
      final services = await _services(_demo());
      Future<void> open() => _pump(
        t,
        services,
        Scaffold(
          body: TwitchAppChatPanel(
            feed: ManualChatFeed(canSend: true, ownLogin: 'moon_watcher'),
          ),
        ),
      );
      await open();
      await t.tap(_k('twitch-history-note-close'));
      await settle(t);
      expect(_k('twitch-history-note'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await open();
      expect(_k('twitch-history-note'), findsNothing);
    });

    testWidgets('from «Streams»', (t) async {
      setSurface(t, const Size(1280, 800));
      final services = await _services(_demo());
      await services.setShowTwitch(true);
      await t.pumpWidget(testApp(services, section: Section.twitch));
      await settle(t);
      await t.tap(_k('twitch-history'));
      await settle(t);
      expect(_k('twitch-history-page'), findsOne);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  group('settings', () {
    testWidgets('sizes, the limit, sync', (t) async {
      final h = _demo()
        ..bytes = 12 * 1000 * 1000
        ..recentMb = 256;
      await _pump(t, await _services(h), const TwitchHistorySettings());
      expect(_text('12 MB · 6 messages'), findsOne);
      expect(_text('38 MB'), findsOne);
      expect(find.text('Up to 256 MB'), findsOne);
      expect(_k('twitch-history-big'), findsNothing);

      await t.tap(_k('twitch-history-recent'));
      await settle(t);
      await t.tap(_k('twitch-history-recent-0'));
      await settle(t);
      expect(h.recentMb, 0);
      expect(find.text(en.twitchHistoryRecentOff), findsOne);

      expect(h.sync, isNull);
      await t.tap(_k('twitch-history-sync'));
      await settle(t);
      expect(h.sync, isTrue);
    });

    testWidgets('who can read the synced ones is never cut off', (t) async {
      for (final (lang, scale) in [('ru', 1.0), ('uk', 2.0)]) {
        await t.pumpWidget(const SizedBox());
        await _pump(
          t,
          await _services(_demo()),
          const TwitchHistorySettings(),
          locale: Locale(lang),
          textScale: scale,
        );
        final hint = lookupAppLocalizations(Locale(lang)).twitchHistorySyncHint;
        final text = t.renderObject<RenderParagraph>(
          find.descendant(of: find.text(hint), matching: find.byType(RichText)),
        );
        expect(text.didExceedMaxLines, isFalse, reason: lang);
      }
    });

    testWidgets('what went wrong is said in plain words', (t) async {
      final h = _demo()
        ..bytes = 600 * 1000 * 1000
        ..sync = true
        ..recordError = 'database_full'
        ..cloud = CoreHistorySync(
          enabled: true,
          lastMs: demoNow.millisecondsSinceEpoch,
          error: 'quota',
          readOnly: false,
          holds: true,
          deleting: false,
          olderOnlyHereMs: demoNow.millisecondsSinceEpoch,
        );
      await _pump(t, await _services(h), const TwitchHistorySettings());
      expect(find.text(en.twitchHistorySyncProblem), findsOne);
      expect(find.text(en.twitchHistoryRecordError), findsOne);
      expect(_k('twitch-history-only-here'), findsOne);
      expect(_k('twitch-history-big'), findsOne);
      expect(_text('quota'), findsNothing);
      expect(_text('database_full'), findsNothing);
    });

    testWidgets('switching off deletes nothing by itself', (t) async {
      final h = _demo();
      await _pump(t, await _services(h), const TwitchHistorySettings());
      await t.tap(_k('twitch-history-keep'));
      await settle(t);
      expect(h.keep, isFalse);
      expect(_k('twitch-history-keep-off-dialog'), findsOne);
      await t.tap(_k('twitch-history-keep-off-leave'));
      await settle(t);
      expect(h.lines, hasLength(6));

      await t.tap(_k('twitch-history-keep'));
      await settle(t);
      expect(h.keep, isTrue);
      expect(_k('twitch-history-keep-off-dialog'), findsNothing);
      await t.tap(_k('twitch-history-keep'));
      await settle(t);
      await t.tap(_k('twitch-history-keep-off-delete'));
      await settle(t);
      // The second question names everything that goes.
      expect(_k('twitch-history-forget-dialog'), findsOne);
      expect(h.forgotten, isEmpty);
    });

    testWidgets('an empty history: no size, no «(no messages)» in a sentence', (
      t,
    ) async {
      await _pump(
        t,
        await _services(FakeTwitchHistory()),
        const TwitchHistorySettings(),
      );
      expect(find.text(en.twitchHistoryLines(0)), findsOne);
      await t.ensureVisible(_k('twitch-history-delete-all'));
      await t.tap(_k('twitch-history-delete-all'));
      await settle(t);
      expect(find.text(en.twitchHistoryDeleteAllNone), findsOne);
    });

    testWidgets('deleting everything: here now, the cloud later', (t) async {
      final h = _demo()
        ..sync = true
        ..cloud = CoreHistorySync(
          enabled: true,
          lastMs: demoNow.millisecondsSinceEpoch,
          readOnly: false,
          holds: true,
          deleting: true,
        );
      await _pump(t, await _services(h), const TwitchHistorySettings());
      await t.ensureVisible(_k('twitch-history-delete-all'));
      await t.tap(_k('twitch-history-delete-all'));
      await settle(t);
      expect(
        find.text(en.twitchHistoryDeleteAllWhat(en.twitchHistoryLines(6))),
        findsOne,
      );
      expect(find.text(en.twitchHistoryDeleteWhereSynced), findsOne);
      expect(find.text(en.twitchHistoryDeleteFinal), findsOne);
      await t.tap(_k('twitch-history-forget-confirm'));
      await settle(t);
      expect(h.forgotten, ['all:']);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(en.twitchHistoryDeletedCloudLater),
        ),
        findsOne,
      );
      expect(_text(en.twitchHistoryLines(0)), findsOne);
    });

    testWidgets('a copy the app cannot delete is not promised', (t) async {
      final cases = [
        ((false, false), null, en.twitchHistoryStaysCloudOff),
        ((true, true), null, en.twitchHistoryStaysCloudReadOnly),
        (null, (false, false), en.twitchHistoryStaysFolder),
      ];

      for (final ((cloud, folder, says), sync) in [
        for (final c in cases) ...[(c, true), (c, false)],
      ]) {
        CoreHistorySync at((bool, bool)? s) => CoreHistorySync(
          enabled: s?.$1 ?? false,
          readOnly: s?.$2 ?? false,
          // Switched off first: only the file of before is left there.
          holds: s != null && !sync,
          deleting: true,
          lastMs: s == null ? null : demoNow.millisecondsSinceEpoch,
        );
        await t.pumpWidget(const SizedBox());
        final h = _demo()
          ..sync = sync
          ..cloud = at(cloud)
          ..folder = at(folder);
        await _pump(t, await _services(h), const TwitchHistorySettings());
        // The settings say it all the time, not only when asked.
        expect(_text(says), findsOne);
        await t.ensureVisible(_k('twitch-history-delete-all'));
        await t.tap(_k('twitch-history-delete-all'));
        await settle(t);
        Finder within(Type of) =>
            find.descendant(of: find.byType(of), matching: _text(says));
        expect(within(KWindow), findsOne);
        await t.tap(_k('twitch-history-forget-confirm'));
        await settle(t);
        expect(within(SnackBar), findsOne);
        expect(_text(en.twitchHistoryDeletedCloudLater), findsNothing);
      }
    });

    testWidgets('closed before «Undo» was gone: deleted by the next start', (
      t,
    ) async {
      final h = _demo();
      final services = await _services(h);
      await _pump(t, services, const TwitchTalkScreen(who: _moss));
      await t.tap(_text('sure, after the stream'));
      await settle(t);
      await t.tap(_k('twitch-history-delete-message'));
      await settle(t);
      expect(h.forgotten, isEmpty);
      // The app goes; another run reads the same preferences.
      final text = await services.preferences.read(
        Preferences.twitchHistoryPending,
      );
      expect(text, contains('line-6'));
      final next = _demo();
      final again = await _services(next);
      await again.preferences.write(Preferences.twitchHistoryPending, text);
      // No room: it waits for one more start.
      next.forgetFailure = StateError('disk');
      await again.init();
      await settle(t, 3);
      expect(next.forgotten, isEmpty);
      next.forgetFailure = null;
      await again.init();
      await settle(t, 3);
      expect(next.forgotten, ['message:line-6']);
      expect(
        await again.preferences.read(Preferences.twitchHistoryPending),
        isNull,
      );
      await t.pump(const Duration(seconds: 12));
      await settle(t);
    });

    test('each goes from the profile it was deleted in', () async {
      final services = await _services(FakeTwitchHistory());
      final pending = PendingForgets(services.preferences);
      await pending.add(
        const PendingForget(CoreForgetScope.message, 'line-1', profile: 'mine'),
      );
      await pending.add(const PendingForget(CoreForgetScope.account, '7'));
      final h = _demo();
      await pending.finish(h);
      expect(h.forgotten, ['message:line-1', 'account:7']);
      expect(h.forgottenIn, ['mine', '']);
      expect(await pending.read(), isEmpty);
    });

    testWidgets('the profile is switched while «Undo» is there', (t) async {
      final h = _demo();
      final profiles = FakeProfiles.demo();
      final services = await demoServices(twitchHistory: h, profiles: profiles);
      await _pump(t, services, const TwitchTalkScreen(who: _moss));
      final mine = (await profiles.activeProfile()).syncId;
      await t.tap(_text('sure, after the stream'));
      await settle(t);
      await t.tap(_k('twitch-history-delete-message'));
      await settle(t);
      await profiles.switchProfile(2);
      expect((await profiles.activeProfile()).syncId, isNot(mine));
      await t.pump(const Duration(seconds: 12));
      await settle(t);
      expect(h.forgotten, ['message:line-6']);
      expect(h.forgottenIn, [mine]);
    });

    testWidgets('sync is asked once, with somebody to sync with', (t) async {
      final h = _demo();
      await _pump(t, await _services(h), const TwitchHistoryScreen());
      expect(_k('twitch-history-sync-question'), findsOne);
      await t.tap(_k('twitch-history-sync-no'));
      await settle(t);
      expect(h.sync, isFalse);
      expect(_k('twitch-history-sync-question'), findsNothing);

      await t.pumpWidget(const SizedBox());
      final alone = await demoServices(
        sync: FakeDeviceSync(id: 'alone', name: 'Alone'),
        twitchHistory: _demo(),
      );
      await _pump(t, alone, const TwitchHistoryScreen());
      expect(_k('twitch-history-sync-question'), findsNothing);
    });
  });

  group('keyboard and remote', () {
    testWidgets('TV: a person, a line, its actions, back', (t) async {
      final h = _demo()..sync = false;
      await _pump(
        t,
        await _services(h),
        const TwitchHistoryScreen(),
        ff: FormFactor.tv,
      );
      expect(_focusIn(t, 'twitch-history-person-moss_lantern'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(_focusIn(t, 'twitch-history-person-quiet_comet'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t);
      // The newest line is under the focus; up goes to older ones.
      expect(_focusIn(t, 'twitch-history-line-line-6'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      expect(_focusIn(t, 'twitch-history-line-line-5'), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t);
      expect(_k('twitch-history-line-sheet'), findsOne);
      expect(_focusIn(t, 'twitch-history-open-moment'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(_focusIn(t, 'twitch-history-delete-message'), isTrue);
      await pressKey(t, LogicalKeyboardKey.escape);
      await settle(t);
      expect(_k('twitch-history-line-sheet'), findsNothing);
      expect(_focusIn(t, 'twitch-history-line-line-5'), isTrue);
    });

    testWidgets('TV, the whole app: the search, the settings, a focus', (
      t,
    ) async {
      setSurface(t, const Size(960, 540));
      final services = await _services(_demo()..sync = false);
      await services.setShowTwitch(true);
      await t.pumpWidget(
        testApp(services, formFactor: FormFactor.tv, section: Section.twitch),
      );
      await settle(t);
      unawaited(openTwitchHistory(t.element(_k('twitch-history'))));
      await settle(t);
      expect(_focusIn(t, 'twitch-history-person-moss_lantern'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      expect(_focusIn(t, 'twitch-history-search'), isTrue);
      // «Back» is over the field, the settings at the end of its row.
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(_focusIn(t, 'twitch-history-settings'), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t);
      // Something is under the focus without a press.
      expect(_focusIn(t, 'twitch-history-keep'), isTrue);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    for (final ff in [FormFactor.tv, FormFactor.desktop]) {
      testWidgets('${ff.name}: a message that comes leaves the focus', (
        t,
      ) async {
        // The people: another one comes above the row under the focus.
        final h = _demo()..sync = false;
        await _pump(t, await _services(h), const TwitchHistoryScreen(), ff: ff);
        Future<void> to(String key, LogicalKeyboardKey by) async {
          for (var i = 0; i < 12 && !_focusIn(t, key); i++) {
            await pressKey(t, by);
          }
          expect(_focusIn(t, key), isTrue, reason: key);
        }

        const comet = 'twitch-history-person-quiet_comet';
        await to(
          comet,
          ff == FormFactor.tv
              ? LogicalKeyboardKey.arrowDown
              : LogicalKeyboardKey.tab,
        );
        h.add('tin_whistle', '@you hello', at: demoNow);
        await t.pump(kHistoryPoll);
        await settle(t);
        expect(_k('twitch-history-person-tin_whistle'), findsOne);
        expect(_focusIn(t, comet), isTrue);
        await pressKey(t, LogicalKeyboardKey.enter);
        await settle(t);
        expect(
          t.widget<TwitchTalkScreen>(find.byType(TwitchTalkScreen)).who.login,
          'quiet_comet',
        );

        // The conversation: a new line below the one under the focus.
        await t.pumpWidget(const SizedBox());
        await _pump(
          t,
          await _services(h),
          const TwitchTalkScreen(who: _moss),
          ff: ff,
        );
        const row = 'twitch-history-line-line-5';
        await to(
          row,
          ff == FormFactor.tv
              ? LogicalKeyboardKey.arrowUp
              : LogicalKeyboardKey.tab,
        );
        h.add('moss_lantern', '@you are you there?', at: demoNow);
        await t.pump(kHistoryPoll);
        await settle(t);
        expect(_text('are you there?'), findsOne);
        expect(_focusIn(t, row), isTrue);
      });
    }

    testWidgets('TV: an emote without a picture is read on the plaque', (
      t,
    ) async {
      double height = 0;
      for (final scale in [1.0, 2.0]) {
        await t.pumpWidget(const SizedBox());
        final h = FakeTwitchHistory()
          ..add(
            'moss_lantern',
            '',
            at: demoNow,
            fragments: const [
              CoreChatFragment(text: 'nice ', overlay: false),
              CoreChatFragment(
                text: 'Kappa',
                emoteKey: 'kappa',
                overlay: false,
              ),
            ],
          );
        await _pump(
          t,
          await _services(h),
          const TwitchTalkScreen(who: _moss),
          ff: FormFactor.tv,
          textScale: scale,
        );
        expect(_focusIn(t, 'twitch-history-line-line-1'), isTrue);
        final code = t.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(HistoryEmote),
            matching: find.byType(RichText),
          ),
        );
        expect(code.text.style!.color, KColors.focusLabel);
        expect(code.text.style!.color, isNot(KColors.focusFill));
        // As on the screen: enlarged once, like the words beside it.
        final box = t.getRect(find.byType(HistoryEmote));
        if (scale == 1) {
          height = box.height;
        } else {
          expect(box.height, closeTo(height * 2, 2));
        }
      }
    });

    testWidgets('TV: the settings and the question before deleting', (t) async {
      final h = _demo();
      await _pump(
        t,
        await _services(h),
        const TwitchHistorySettings(),
        ff: FormFactor.tv,
      );
      for (var i = 0; i < 10; i++) {
        if (_focusIn(t, 'twitch-history-delete-all')) break;
        await pressKey(t, LogicalKeyboardKey.arrowDown);
      }
      expect(_focusIn(t, 'twitch-history-delete-all'), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t);
      // «Cancel» is under the focus: one press deletes nothing.
      expect(_focusIn(t, 'twitch-history-forget-cancel'), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t);
      expect(h.forgotten, isEmpty);
    });

    testWidgets('desktop: Tab, Enter, Esc in the field', (t) async {
      await _pump(
        t,
        await _services(_demo()..sync = false),
        const TwitchHistoryScreen(),
        ff: FormFactor.desktop,
      );
      await _type(t, 'twitch-history-search', 'bridge');
      expect(find.byType(HistoryLineRow), findsOne);
      await pressKey(t, LogicalKeyboardKey.escape);
      await settle(t);
      expect(_k('twitch-history-person-moss_lantern'), findsOne);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(_focusIn(t, 'twitch-history-person-moss_lantern'), isTrue);
      await pressKey(t, LogicalKeyboardKey.enter);
      await settle(t);
      expect(_k('twitch-talk-page'), findsOne);
    });
  });

  group('layout', () {
    for (final ff in FormFactor.values) {
      for (final (name, page) in [
        ('people', const TwitchHistoryScreen() as Widget),
        ('conversation', const TwitchTalkScreen(who: _moss)),
        ('settings', const TwitchHistorySettings()),
      ]) {
        for (final lang in ['ru', 'uk']) {
          testWidgets('$name fits: ${ff.name}, $lang, text ×2', (t) async {
            final h = _demo()..bytes = 600 * 1000 * 1000;
            await _pump(
              t,
              await _services(h),
              page,
              ff: ff,
              locale: Locale(lang),
              textScale: 2,
            );
            expect(t.takeException(), isNull);
          });
        }
      }
    }
  });

  group('names', () {
    for (final (lang, scale, width) in [
      ('ru', 1.5, 360.0),
      ('uk', 2.0, 390.0),
      ('ru', 2.0, 360.0),
    ]) {
      testWidgets('a name is not cut: $lang, ×$scale, $width', (t) async {
        await _pump(
          t,
          await _services(_demo()..sync = false),
          const TwitchHistoryScreen(),
          locale: Locale(lang),
          textScale: scale,
          size: Size(width, 844),
        );
        for (final who in ['moss_lantern', 'quiet_comet']) {
          final name = t.renderObject<RenderParagraph>(
            find.descendant(
              of: find.descendant(
                of: _k('twitch-history-person-$who'),
                matching: find.text(who),
              ),
              matching: find.byType(RichText),
            ),
          );
          expect(name.didExceedMaxLines, isFalse, reason: who);
          expect(name.size.width, greaterThan(100));
        }
      });
    }
  });

  group('the moment of the recording', () {
    final start = DateTime(2026, 11, 14, 18);
    CoreHistoryLine said(Duration at, {String? vod, Duration? offset}) =>
        FakeTwitchHistory().add(
          'moss_lantern',
          'look at that!',
          at: start.add(at),
          vodId: vod,
          vodOffsetMs: offset?.inMilliseconds,
        );
    FakeTwitchBackend twitch(List<TwitchVideo> videos) =>
        FakeTwitchBackend(now: demoNow, videos: videos);

    test('the own recording first, ten seconds earlier', () async {
      final m = await findChatMoment(
        said(const Duration(minutes: 30)),
        archive: FakeTwitchArchive(saved: [_recording('pixelheron', start)]),
        backend: twitch([_vod('501', start)]),
      );
      expect(m, isA<MomentInFile>());
      expect((m as MomentInFile).at, const Duration(minutes: 29, seconds: 50));
    });

    test('another channel or time is not the recording', () async {
      for (final f in [
        _recording('lunaforge', start),
        _recording('pixelheron', start.add(const Duration(hours: 1))),
        _recording('pixelheron', start, length: const Duration(minutes: 5)),
      ]) {
        final m = await findChatMoment(
          said(const Duration(minutes: 30)),
          archive: FakeTwitchArchive(saved: [f]),
          backend: twitch(const []),
        );
        expect(m, isA<MomentGone>());
      }
    });

    test('the VOD it came from, then the one on air then', () async {
      final known = await findChatMoment(
        said(
          const Duration(minutes: 30),
          vod: '502',
          offset: const Duration(seconds: 5),
        ),
        backend: twitch([_vod('501', start), _vod('502', start)]),
      );
      expect((known as MomentInVod).videoId, '502');
      expect(known.at, Duration.zero);
      final found = await findChatMoment(
        said(const Duration(minutes: 30)),
        backend: twitch([
          _vod('500', start.subtract(const Duration(days: 1))),
          _vod('501', start),
        ]),
      );
      expect((found as MomentInVod).videoId, '501');
      expect(found.at, const Duration(minutes: 29, seconds: 50));
    });

    test('Twitch deleted it, or cannot be asked', () async {
      expect(
        await findChatMoment(
          said(
            const Duration(minutes: 1),
            vod: '502',
            offset: const Duration(minutes: 1),
          ),
          backend: twitch(const []),
        ),
        isA<MomentGone>(),
      );
      final off = FakeTwitchBackend(now: demoNow, signedIn: false);
      expect(
        await findChatMoment(said(Duration.zero), backend: off),
        isA<MomentUnknown>(),
      );
      expect(
        await findChatMoment(
          said(Duration.zero, vod: '502', offset: const Duration(minutes: 1)),
          backend: off,
        ),
        isA<MomentInVod>(),
      );
    });

    Future<void> openSheet(
      WidgetTester t,
      FakeTwitchHistory h,
      AppServices services, {
      bool leavePlayer = false,
    }) async {
      await _pump(
        t,
        services,
        TwitchTalkScreen(who: _moss, leavePlayer: leavePlayer),
      );
      await t.tap(_text('look at that!'));
      await settle(t);
    }

    FakeTwitchHistory one() => FakeTwitchHistory()
      ..add(
        'moss_lantern',
        'look at that!',
        at: start.add(const Duration(minutes: 30)),
      );

    testWidgets('the VOD plays from there, not from where it was left', (
      t,
    ) async {
      final h = one();
      final services = await _services(h, twitch: twitch([_vod('501', start)]));
      TwitchPlayTarget? played;
      services.twitch
        ..nativePlayer = ((_, target) async => played = target)
        ..embedPlayer = ((_, target) async => played = target);
      await openSheet(t, h, services);
      expect(find.text(en.twitchHistoryMomentVod('0:29:50')), findsOne);
      await t.tap(_k('twitch-history-open-moment'));
      await settle(t);
      expect(played?.videoId, '501');
      expect(played?.startAt, const Duration(minutes: 29, seconds: 50));
      expect(played?.exact, isTrue);
    });

    testWidgets('a saved recording opens in its player', (t) async {
      final h = one();
      final services = await _services(
        h,
        archive: FakeTwitchArchive(saved: [_recording('pixelheron', start)]),
      );
      await openSheet(t, h, services);
      expect(find.text(en.twitchHistoryMomentFile('0:29:50')), findsOne);
      await t.tap(_k('twitch-history-open-moment'));
      await settle(t);
      final player = t.widget<TwitchSavedPlayerScreen>(
        find.byType(TwitchSavedPlayerScreen),
      );
      expect(
        player.request.startPositionMs,
        const Duration(minutes: 29, seconds: 50).inMilliseconds,
      );
    });

    testWidgets('gone: said so, and nothing opens', (t) async {
      final h = one();
      final services = await _services(h, twitch: twitch(const []));
      await openSheet(t, h, services);
      expect(find.text(en.twitchHistoryMomentGone), findsOne);
      final said = t.getSemantics(find.text(en.twitchHistoryMomentGone));
      expect(
        said,
        matchesSemantics(
          label: en.twitchHistoryMomentGone,
          hasEnabledState: true,
          isEnabled: false,
        ),
      );
      await t.tap(_k('twitch-history-open-moment'));
      await settle(t);
      expect(_k('twitch-history-line-sheet'), findsOne);
    });

    testWidgets('Twitch did not answer: a press asks again', (t) async {
      final h = one();
      final backend = _Shaky([_vod('501', start)]);
      final services = await _services(h, twitch: backend);
      await openSheet(t, h, services);
      expect(find.text(en.twitchHistoryMomentUnknown), findsOne);
      await t.tap(_k('twitch-history-open-moment'));
      await settle(t);
      expect(find.text(en.twitchHistoryMomentVod('0:29:50')), findsOne);
    });

    testWidgets('opened over a player: the player closes first', (t) async {
      final h = one();
      final services = await _services(h, twitch: twitch([_vod('501', start)]));
      var played = 0;
      services.twitch
        ..nativePlayer = ((_, _) async => played++)
        ..embedPlayer = ((_, _) async => played++);
      await _pump(
        t,
        services,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  key: const ValueKey('a-player'),
                  body: Builder(
                    builder: (context) => TextButton(
                      onPressed: () =>
                          openTwitchTalk(context, _moss, leavePlayer: true),
                      child: const Text('talk'),
                    ),
                  ),
                ),
              ),
            ),
            child: const Text('player'),
          ),
        ),
      );
      await t.tap(find.text('player'));
      await settle(t);
      await t.tap(find.text('talk'));
      await settle(t);
      await t.tap(_text('look at that!'));
      await settle(t);
      await t.tap(_k('twitch-history-open-moment'));
      await settle(t);
      expect(played, 1);
      expect(find.byKey(const ValueKey('a-player')), findsNothing);
      expect(find.text('player'), findsOne);
    });
  });

  group('in glass and light (DSN-054)', () {
    void noMaterial() {
      for (final type in [
        AlertDialog,
        ListTile,
        TextButton,
        FilledButton,
        CircularProgressIndicator,
      ]) {
        expect(find.byType(type), findsNothing, reason: '$type');
      }
    }

    for (final ff in FormFactor.values) {
      testWidgets('nothing of Material is left: ${ff.name}', (t) async {
        final services = await _services(_demo());
        for (final page in const [
          TwitchHistoryScreen(),
          TwitchTalkScreen(who: _moss),
          TwitchHistorySettings(),
        ]) {
          await _pump(t, services, page, ff: ff);
          noMaterial();
          await t.pumpWidget(const SizedBox());
        }
        // What can be done with a line, and the question before a deletion.
        await _pump(t, services, const TwitchTalkScreen(who: _moss), ff: ff);
        await t.tap(find.byType(HistoryLineRow).first);
        await settle(t);
        expect(_k('twitch-history-delete-message'), findsOne);
        noMaterial();
        await t.pumpWidget(const SizedBox());
        await _pump(t, services, const TwitchTalkScreen(who: _moss), ff: ff);
        await t.tap(_k('twitch-talk-delete'));
        await settle(t);
        expect(_k('twitch-history-forget-dialog'), findsOne);
        noMaterial();
        // The remote and Enter begin at the way out.
        final focused = FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<KButton>();
        expect(focused?.key, const ValueKey('twitch-history-forget-cancel'));
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('a long name is smaller, not cut', (t) async {
      const long = (
        userId: 'u-moss_lantern',
        login: 'moss_lantern',
        name: 'moss_lantern_of_the_shore',
      );
      await _pump(
        t,
        await _services(_demo()),
        const TwitchTalkScreen(who: long),
        size: const Size(320, 640),
      );
      final title = find.text(long.name).first;
      expect(t.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
      final box = t.getRect(title);
      expect(box.right, lessThan(t.getRect(_k('twitch-talk-delete')).left));
    });

    testWidgets('a history that is empty: the moon, one action, no search', (
      t,
    ) async {
      await _pump(
        t,
        await _services(FakeTwitchHistory()),
        const TwitchHistoryScreen(),
      );
      expect(find.byType(MoonPage), findsOne);
      expect(_k('twitch-history-search'), findsNothing);
    });

    testWidgets('only the recent chat is kept: it can be searched', (t) async {
      await _pump(
        t,
        await _services(FakeTwitchHistory(recentBytes: 1000)),
        const TwitchHistoryScreen(),
      );
      expect(_k('twitch-history-search'), findsOne);
    });
  });
}
