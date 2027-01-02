// SPDX-License-Identifier: MPL-2.0
//
// TWI-028: a saved stream plays offline as one thing — the video file,
// the chat from its saved file in step with the video, the chapters on
// the scrubber and in the chapter strip, the cover; the next part brings
// its own chat; a saved file goes out for TwitchDownloader. Made-up files
// and lines, fake engine; nothing asks Twitch. Full builds only:
//   flutter test test/twitch_saved_player_test.dart --dart-define=KINOLUNE_FLAVOR=full

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch_archive.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/replay_feed.dart';
import 'package:kinolune/features/twitch/chat/replay_panel.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_archive_screens.dart';
import 'package:kinolune/screens/twitch/twitch_saved_player.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/twitch_archive.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' hide Artwork;
import 'package:pa_player/testing.dart';
// ignore: implementation_imports
import 'package:pa_player/src/video/tv/tv_panel.dart';

import 'support/test_app.dart';

const _desktop = Size(1440, 900);

/// A saved VOD with two chapters, its chat file and cover beside it.
TwitchSavedFile _file(int id, {String? title}) => TwitchSavedFile(
  assetId: id,
  kind: TwitchSavedKind.vod,
  userId: '7001',
  login: 'pixelheron',
  displayName: 'PixelHeron',
  videoId: '88000$id',
  title: title ?? 'Night shift $id',
  recordedAt: DateTime(2026, 11, 10 + id, 20),
  duration: const Duration(hours: 3),
  path: '/media/twitch/pixelheron/88000$id.mp4',
  hasChat: true,
  chapters: 2,
  chapterList: const [
    TwitchChapter(
      gameId: '512953',
      gameName: 'Starfall Tactics',
      start: Duration.zero,
      end: Duration(hours: 1),
    ),
    TwitchChapter(
      gameId: '509658',
      gameName: 'Just Chatting',
      start: Duration(hours: 1),
    ),
  ],
  chatPath: '/media/twitch/pixelheron/88000$id.json',
  thumbnailPath: '/media/twitch/pixelheron/88000$id-thumb.jpg',
);

/// A line every 700 ms of the file [id]: `f<id> at <s> s`.
List<ReplayLine> _lines(int id) => [
  for (var t = 0; t <= 3600000; t += 700)
    ReplayLine(
      t,
      ChatLine(
        id: 'f$id-$t',
        login: 'viewer',
        displayName: 'Viewer',
        fragments: [ChatFragment.text('f$id at ${t ~/ 1000} s')],
      ),
    ),
];

bool _showing(WidgetTester t, String text) => t
    .widgetList<RichText>(find.byType(RichText))
    .any((r) => r.text.toPlainText().contains(text));

class _Harness {
  final engines = <FakePlayerEngine>[];
  final opened = <TwitchSavedFile>[];
  final progress = <(int, int)>[];

  FakePlayerEngine get engine => engines.last;

  Widget screen(
    TwitchSavedFile f, {
    Future<TwitchSavedNext?> Function()? next,
  }) => TwitchSavedPlayerScreen(
    file: f,
    request: savedFileRequest(f, title: f.title),
    onProgress: (pos, dur) => progress.add((pos, dur)),
    loadNext: next,
    engineFactory: ({bool video = true}) {
      final e = FakePlayerEngine(loadedDuration: const Duration(hours: 3));
      engines.add(e);
      return e;
    },
    chat: (context, file) async {
      opened.add(file);
      return ReplayChatFeed(
        ManualReplaySource(_lines(file.assetId), channel: file.channel),
        window: 40,
      );
    },
  );
}

Future<(_Harness, AppServices)> _open(
  WidgetTester t,
  TwitchSavedFile f, {
  Future<TwitchSavedNext?> Function()? next,
  FormFactor formFactor = FormFactor.desktop,
  Size size = _desktop,
}) async {
  setSurface(t, size);
  final services = await twitchServices(
    twitchNative: true,
    twitchArchive: FakeTwitchArchive(saved: [f]),
  );
  await services.setLocale(const Locale('ru'));
  final h = _Harness();
  await t.pumpWidget(
    testApp(services, section: Section.twitch, formFactor: formFactor),
  );
  await settle(t);
  final nav = t.state<NavigatorState>(find.byType(Navigator).first);
  // ignore: unawaited_futures
  nav.push(MaterialPageRoute<void>(builder: (_) => h.screen(f, next: next)));
  await settle(t, 10);
  return (h, services);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 4);
}

void main() {
  setUpAll(loadAppFonts);
  const full = AppFlavor.twitchNative;

  test('the request carries the file, its chapters and cover', () {
    final f = _file(1);
    final r = savedFileRequest(f, title: 'x', startPositionMs: 42);
    expect(r.uri, f.path);
    expect(r.itemId, 'twitch:vod:880001');
    expect(r.startPositionMs, 42);
    expect(r.artworkUri, f.thumbnailPath);
    expect(
      [for (final c in r.chapters!) c.title],
      ['Starfall Tactics', 'Just Chatting'],
    );
    expect(r.chapters![1].start, const Duration(hours: 1));
    // No chapters in the library: the engine reads the file's own.
    final bare = TwitchSavedFile(
      assetId: 9,
      kind: TwitchSavedKind.vod,
      userId: '1',
      title: 't',
      path: '/x.mkv',
    );
    expect(savedFileRequest(bare, title: 't').chapters, isNull);
  });

  // TWI-028 "done when": the saved stream offline shows the video, the
  // chat in step with the video, the chapters and the cover.
  testWidgets('offline: video, chat in step, chapters', (t) async {
    final f = _file(1);
    final (h, _) = await _open(t, f);
    final l = t.element(find.byType(TwitchSavedPlayerScreen)).l10n;
    expect(h.engine.uris, contains(f.path));
    expect(h.opened.single.chatPath, f.chatPath);
    // Chapter strip over the scrubber.
    expect(find.byKey(const ValueKey('twitch-saved-chapters')), findsOneWidget);
    // Chat beside the video.
    final video = t.getRect(find.byType(PlayerScreen));
    final chat = t.getRect(find.byType(TwitchReplayChatPanel));
    expect(chat.left, greaterThanOrEqualTo(video.right));
    expect(find.text(l.twitchReplayChatTitle), findsOneWidget);
    // The words belong to a page: no yellow lines under them.
    for (final e in find.byType(RichText).evaluate()) {
      final style = (e.widget as RichText).text.style;
      expect(style?.decoration, isNot(TextDecoration.underline));
    }

    h.engine.emit(
      (s) => s.copyWith(position: const Duration(minutes: 12), playing: true),
    );
    await settle(t, 4);
    // 720000 ms; lines every 700 ms: the newest is 719600.
    expect(_showing(t, 'f1 at 719 s'), isTrue);
    expect(_showing(t, 'f1 at 721 s'), isFalse);
    await capture(t, 'twi-028/01-saved-stream-offline-desktop');

    // A seek redraws the chat at the new place.
    await h.engine.seek(const Duration(minutes: 3));
    await settle(t, 4);
    expect(_showing(t, 'f1 at 179 s'), isTrue);
    expect(_showing(t, 'f1 at 719 s'), isFalse);

    // The chat can be hidden and shown again.
    await t.tap(find.byKey(const ValueKey('twitch-saved-chat-toggle')));
    await settle(t, 4);
    expect(find.byType(TwitchReplayChatPanel).hitTestable(), findsNothing);
    await _close(t);
  }, skip: !full);

  // DSN-072: on a TV it has the panel of a film too.
  testWidgets('a TV: the panel with the chat and the chapters', (t) async {
    await _open(
      t,
      _file(1),
      formFactor: FormFactor.tv,
      size: const Size(1920, 1080),
    );
    t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.show();
    await settle(t, 6);
    final panel = find.byKey(const ValueKey('tv-panel'));
    // The word itself stands over the button the remote is on.
    Finder word(String text) => find.descendant(
      of: panel,
      matching: find.byWidgetPredicate(
        (w) => w is TvPanelAction && w.word == text,
      ),
    );
    expect(panel, findsOneWidget);
    expect(word('Чат'), full ? findsOneWidget : findsNothing);
    expect(word('Главы'), findsOneWidget);
    expect(word('Субтитры'), findsNothing);
    expect(find.byKey(const ValueKey('osd-scrubber')), findsOneWidget);
    await capture(t, 'tv-stream-saved');
    if (full) {
      await t.tap(find.byKey(const ValueKey('twitch-saved-chat-toggle')));
      await settle(t, 6);
      expect(find.byType(TwitchReplayChatPanel).hitTestable(), findsNothing);
    }
    await _close(t);
  });

  testWidgets('the next part brings its own chat', (t) async {
    final first = _file(1);
    final second = _file(2);
    final (h, _) = await _open(
      t,
      first,
      next: () async => TwitchSavedNext(
        file: second,
        request: savedFileRequest(second, title: second.title),
        onProgress: (_, _) {},
      ),
    );
    expect(h.opened.map((f) => f.assetId), [1]);
    final state = t.state<TwitchSavedPlayerScreenState>(
      find.byType(TwitchSavedPlayerScreen),
    );
    final player = t.state<PlayerScreenState>(find.byType(PlayerScreen));
    final item = await player.widget.loadNext!();
    // The next file's first position: it is the one playing now.
    item!.onProgress(1000, 10000);
    await settle(t, 6);
    expect(h.opened.map((f) => f.assetId), [1, 2]);
    expect(state.file.assetId, 2);
    expect(state.chat, isNotNull);
    await _close(t);
  }, skip: !full);

  testWidgets('a phone in portrait: the chat below the video', (t) async {
    final (_, _) = await _open(
      t,
      _file(1),
      formFactor: FormFactor.phone,
      size: const Size(400, 860),
    );
    final video = t.getRect(find.byType(PlayerScreen));
    final chat = t.getRect(find.byType(TwitchReplayChatPanel));
    expect(chat.top, greaterThanOrEqualTo(video.bottom - 1));
    await _close(t);
  }, skip: !full);

  testWidgets('export for TwitchDownloader from the saved list', (t) async {
    final f = _file(1);
    setSurface(t, _desktop);
    final services = await twitchServices(
      twitchNative: true,
      twitchArchive: FakeTwitchArchive(saved: [f]),
    );
    await t.pumpWidget(testApp(services, section: Section.twitch));
    await settle(t);
    final context = t.element(find.byType(Navigator).first);
    final r = await exportForTwitchDownloader(
      context,
      f,
      path: '/media/export',
    );
    await settle(t, 2);
    expect(r?.chapters, 2);
    expect(r?.cover, isTrue);
    final archive = services.visibleArchive! as FakeTwitchArchive;
    expect(archive.exported, [(1, '/media/export')]);
    final l = context.l10n;
    expect(find.text(l.twitchArchiveExportDone('/media/export')), findsOne);
    await _close(t);
  }, skip: !full);

  testWidgets('the saved cover is on the stream in the library', (t) async {
    final f = _file(1);
    final (_, services) = await _open(t, f);
    await t.pumpWidget(testApp(services, section: Section.twitch));
    await settle(t);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    // ignore: unawaited_futures
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const TwitchArchiveScreen(refresh: Duration(hours: 1)),
      ),
    );
    await settle(t);
    expect(
      find.byWidgetPredicate((w) => w is Artwork && w.url == f.thumbnailPath),
      findsWidgets,
    );
    await _close(t);
  }, skip: !full);
}
