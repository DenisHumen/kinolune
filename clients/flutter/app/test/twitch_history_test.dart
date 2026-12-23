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
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/fakes/fake_twitch_history.dart';
import 'package:kinolune/features/twitch/chat/chat_host.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/history/history_page.dart';
import 'package:kinolune/features/twitch/history/history_settings_page.dart';
import 'package:kinolune/features/twitch/history/history_talk.dart';
import 'package:kinolune/features/twitch/history/history_widgets.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_saved_player.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart' show Section;
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/twitch/chat_moment.dart';
import 'package:kinolune/twitch/twitch_archive.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_service.dart';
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
      await settle(t);
      expect(h.forgotten, ['person:moss_lantern']);
      expect(find.text(en.twitchHistoryDeletedHere), findsOne);
      await t.pump(kHistoryPoll);
      await settle(t);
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
          lastMs: demoNow.millisecondsSinceEpoch,
          error: 'quota',
          readOnly: false,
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

    testWidgets('deleting everything: here now, the cloud later', (t) async {
      final h = _demo()
        ..sync = true
        ..cloud = CoreHistorySync(
          lastMs: demoNow.millisecondsSinceEpoch,
          readOnly: false,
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

    testWidgets('TV: up from the list to the search and the settings', (
      t,
    ) async {
      final h = _demo()..sync = false;
      await _pump(
        t,
        await _services(h),
        const TwitchHistoryScreen(),
        ff: FormFactor.tv,
      );
      await pressKey(t, LogicalKeyboardKey.arrowUp);
      expect(_focusIn(t, 'twitch-history-search'), isTrue);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(_focusIn(t, 'twitch-history-person-moss_lantern'), isTrue);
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
      await t.tap(_k('twitch-history-open-moment'));
      await settle(t);
      expect(_k('twitch-history-line-sheet'), findsOne);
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
}
