// SPDX-License-Identifier: MPL-2.0
//
// PLAY-AND-003: «Плеер: Стандартный / Media3 (бета)» — kept, shown on
// Android only; Media3 gets what it can open and hands back where it
// stopped, and a file it cannot open goes to the standard player.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/integration/library.dart' show Progress;
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/screens/playback_media3.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';
import 'package:pa_player_android/pa_player_android.dart';

import 'support/test_app.dart';

Future<AppServices> _services(MemoryPreferences prefs) async {
  final s = AppServices(
    library: FakeLibrary.demo(scanStepDelay: Duration.zero),
    secureStore: MemorySecureStore(),
    preferences: prefs,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    clock: () => demoNow,
  );
  await s.init();
  await s.setShowAdvancedSettings(true);
  return s;
}

Finder _page() => settingsContent();

Future<bool> _shows(WidgetTester t, Key key) async {
  // DSN-029: the player settings live in «Воспроизведение».
  await openSettingsGroup(t, 'playback');
  final f = find.byKey(key);
  if (f.evaluate().isEmpty) {
    try {
      await t.scrollUntilVisible(f, 200, scrollable: _page(), maxScrolls: 80);
    } on StateError {
      return false;
    }
  }
  return f.evaluate().isNotEmpty;
}

const _tile = ValueKey('settings-android-player');

final _request = PlayRequest(
  uri: 'http://127.0.0.1:41234/token/src/Movies/Dune.mkv',
  title: 'Dune',
  startPositionMs: 60000,
  durationMs: 9000000,
);

/// A fake `PaPlayerAndroid.open` that records its call and returns [state].
class _Open {
  _Open(this.state, {this.error});

  final Map<String, Object?>? state;
  final Object? error;
  List<PlayerItem>? items;
  int? start;
  bool? nativeOsd;
  Map<String, Object?>? display;
  String? audioOutput;
  String? tag;

  Future<Map<String, Object?>?> call(
    List<PlayerItem> items, {
    int startPositionMs = 0,
    bool nativeOsd = false,
    Map<String, Object?>? display,
    String? audioOutput,
    String? tag,
  }) async {
    this.tag = tag;
    this.items = items;
    start = startPositionMs;
    this.nativeOsd = nativeOsd;
    this.display = display;
    this.audioOutput = audioOutput;
    if (error case final e?) throw e;
    return state;
  }
}

Future<Media3Result?> _play(_Open open) => playInMedia3(
  _request,
  itemId: 'm1',
  display: const DisplayMatchSettings(),
  audioOutput: AudioOutputMode.decode,
  open: open.call,
);

void main() {
  test('standard by default, Media3 is kept', () async {
    final prefs = MemoryPreferences();
    final s = await _services(prefs);
    expect(s.androidPlayer.value, AndroidPlayer.standard);
    expect(prefs.values[Preferences.androidPlayer], isNull);

    await s.setAndroidPlayer(AndroidPlayer.media3);
    expect(prefs.values[Preferences.androidPlayer], 'media3');
    expect((await _services(prefs)).androidPlayer.value, AndroidPlayer.media3);

    await s.setAndroidPlayer(AndroidPlayer.standard);
    expect(prefs.values[Preferences.androidPlayer], isNull);
  });

  test('an unknown stored value is the standard player', () async {
    final prefs = MemoryPreferences();
    await prefs.write(Preferences.androidPlayer, 'vlc');
    expect(
      (await _services(prefs)).androidPlayer.value,
      AndroidPlayer.standard,
    );
  });

  test('Media3 takes files, content and the proxy URL, not joined parts', () {
    expect(media3Plays('/storage/emulated/0/Movies/a.mkv'), isTrue);
    expect(media3Plays('file:///sdcard/a.mkv'), isTrue);
    expect(media3Plays('content://media/external/video/1'), isTrue);
    expect(media3Plays(_request.uri), isTrue);
    expect(media3Plays('https://jellyfin.local/videos/1/master.m3u8'), isTrue);
    expect(media3Plays(partsUri(['/a/cd1.avi', '/a/cd2.avi'])), isFalse);
    expect(media3Plays('smb://nas/share/a.mkv'), isFalse);
  });

  test('Media3 gets the stream URL, start, display and sound', () async {
    final open = _Open({'position_ms': 120000, 'duration_ms': 9000000});
    final result = await _play(open);
    expect(open.items!.single.uri, _request.uri);
    expect(open.items!.single.title, 'Dune');
    expect(open.start, 60000);
    expect(open.nativeOsd, isTrue);
    expect(open.display, const DisplayMatchSettings().toJson());
    expect(open.audioOutput, 'decode');
    expect(open.tag, 'm1');
    expect(result, (positionMs: 120000, durationMs: 9000000));
  });

  test('a finished video is saved at its end', () async {
    final result = await _play(
      _Open({
        'position_ms': 8999000,
        'duration_ms': 9000000,
        'completed': true,
      }),
    );
    expect(result, (positionMs: 9000000, durationMs: 9000000));
  });

  test('closed without a state: the start position stays', () async {
    expect(await _play(_Open(null)), (positionMs: 60000, durationMs: 9000000));
  });

  test('a file Media3 cannot open goes to the standard player', () async {
    final result = await _play(
      _Open({
        'loaded': false,
        'error': {'kind': 'decoder', 'message': 'no decoder'},
        'position_ms': 0,
      }),
    );
    expect(result, isNull);
  });

  test('a player that does not start goes to the standard player', () async {
    expect(
      await _play(_Open(null, error: PlatformException(code: 'busy'))),
      isNull,
    );
    expect(await _play(_Open(null, error: MissingPluginException())), isNull);
  });

  testWidgets(
    'on Android the tile switches to Media3',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (t) async {
      final prefs = MemoryPreferences();
      final s = await _services(prefs);
      setSurface(t, const Size(412, 915));
      await t.pumpWidget(testApp(s, section: Section.settings));
      await settle(t, 8);
      expect(await _shows(t, _tile), isTrue);
      expect(find.text('Standard'), findsOneWidget);
      await t.ensureVisible(find.byKey(_tile));
      await settle(t, 3);
      await t.tap(find.byKey(_tile));
      await settle(t, 4);
      await t.tap(find.byKey(const ValueKey('settings-android-player-1')));
      await settle(t, 6);
      expect(s.androidPlayer.value, AndroidPlayer.media3);
      expect(prefs.values[Preferences.androidPlayer], 'media3');
      expect(find.text('Media3 (beta)'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    },
  );

  testWidgets(
    'BUG-611: the tile waits behind «Дополнительно»',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (t) async {
      final s = await _services(MemoryPreferences());
      await s.setShowAdvancedSettings(false);
      setSurface(t, const Size(412, 915));
      await t.pumpWidget(testApp(s, section: Section.settings));
      await settle(t, 8);
      expect(await _shows(t, _tile), isFalse);
      // The switch at the bottom names what it opens.
      expect(find.textContaining('Player'), findsWidgets);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    },
  );

  testWidgets(
    'not on a desktop',
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
    (t) async {
      final s = await _services(MemoryPreferences());
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(testApp(s, section: Section.settings));
      await settle(t, 8);
      expect(await _shows(t, _tile), isFalse);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    },
  );

  group('a playback lost with the app (low memory, process death)', () {
    Future<Progress?> restore(
      ({String tag, Map<String, Object?> state})? last,
    ) async {
      final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
      await restoreMedia3Progress(
        library,
        take: () async => last,
        clock: () => demoNow,
      );
      return library.progress('m1');
    }

    test('its position is saved on the next start', () async {
      final p = await restore((
        tag: 'm1',
        state: {'position_ms': 61000, 'duration_ms': 9000000},
      ));
      expect(p?.positionMs, 61000);
      expect(p?.durationMs, 9000000);
    });

    test('a finished one is saved at its end', () async {
      final p = await restore((
        tag: 'm1',
        state: {
          'position_ms': 8990000,
          'duration_ms': 9000000,
          'completed': true,
        },
      ));
      expect(p?.positionMs, 9000000);
    });

    test('nothing to restore, or a state without a position', () async {
      final before = await restore(null);
      final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
      await restoreMedia3Progress(
        library,
        take: () async => (tag: 'm1', state: <String, Object?>{}),
      );
      expect(await library.progress('m1'), before);
    });

    test('no plugin: nothing happens', () async {
      final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
      await restoreMedia3Progress(
        library,
        take: () async => throw MissingPluginException(),
      );
    });
  });
}
