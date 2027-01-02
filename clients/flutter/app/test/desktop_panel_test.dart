// SPDX-License-Identifier: MPL-2.0
//
// The files of the panel of Kinolune OS Desktop (DSN-078): what of the
// Continue row is in them, when they are written and when they go away.
@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/app_links.dart';
import 'package:kinolune/platform/continue_widget.dart' show ContinueCard;
import 'package:kinolune/platform/desktop_panel.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart' show Section;
import 'package:flutter/widgets.dart' show Locale, Size, ValueKey;

import 'support/test_app.dart';

const _hour = 3600000;

Progress _p(String id, int pos, {int length = _hour, int at = 1}) => Progress(
  itemId: id,
  positionMs: pos,
  durationMs: length,
  updatedAt: DateTime(2031, 1, 1, 0, at),
);

LibraryItem _film(String id, {String? backdrop}) => LibraryItem(
  id: id,
  kind: ItemKind.movie,
  title: 'Film $id',
  filePath: '/media/$id.mkv',
  backdropUrl: backdrop,
);

const _show = LibraryItem(
  id: 's1',
  kind: ItemKind.show,
  title: 'The Show',
  filePath: '/media/show',
);
const _episode = LibraryItem(
  id: 'e1',
  kind: ItemKind.episode,
  title: 'Pilot',
  filePath: '/media/show/1.mkv',
  showId: 's1',
  season: 1,
  episode: 2,
);

/// A film under way and one not started.
FakeLibrary _library() => FakeLibrary.items(
  [_film('a', backdrop: 'https://img/a.jpg'), _film('b')],
  progress: [_p('a', _hour ~/ 4)],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory state;
  setUp(() => state = Directory.systemTemp.createTempSync('panel'));
  tearDown(() => state.deleteSync(recursive: true));

  File titlesFile() => File('${state.path}/continue.json');

  Map<String, Object?>? read(String name) {
    final f = File('${state.path}/$name');
    return f.existsSync()
        ? jsonDecode(f.readAsStringSync()) as Map<String, Object?>
        : null;
  }

  List<Map<String, Object?>>? titles() =>
      (read('continue.json')?['titles'] as List?)?.cast<Map<String, Object?>>();
  List<Object?>? ids() => titles()?.map((t) => t['id']).toList();
  String? slot() => read('panel.json')?['slot'] as String?;
  String? library() => read('panel.json')?['library'] as String?;
  List<String> pictures() {
    final d = Directory('${state.path}/panel');
    return d.existsSync() ? [for (final f in d.listSync()) f.path] : const [];
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'panel.json: ${read('panel.json')}');
  }

  /// Long enough for a write that must not come.
  Future<void> calm() => Future.delayed(const Duration(milliseconds: 150));

  DesktopPanel start(
    AppServices services, {
    Future<Uint8List?> Function(ContinueCard card)? picture,
  }) {
    final panel = DesktopPanel(
      services,
      folder: state,
      supported: true,
      delay: const Duration(milliseconds: 10),
      picture: picture ?? (_) async => Uint8List.fromList([1, 2, 3]),
    );
    addTearDown(panel.dispose);
    return panel..start();
  }

  test('a film and an episode, as the panel draws them', () async {
    final services = await demoServices(
      library: FakeLibrary.items(
        [_film('a', backdrop: 'https://img/a.jpg'), _show, _episode],
        // 51 minutes and a half of an hour; a film just begun.
        progress: [
          _p('a', _hour - 510000, at: 2),
          _p('e1', _hour ~/ 50, at: 1),
        ],
      ),
    );
    await services.setLocale(const Locale('en'));
    start(services);
    await until(() => titles()?.first['picture'] != null);
    expect(read('continue.json')!['version'], 1);
    final [film, episode] = titles()!;
    final picture = film['picture']! as String;
    expect(film, {
      'id': 'a',
      'title': 'Film a',
      'line': null,
      'part': .85,
      'minutes': 9,
      'picture': picture,
      'link': 'kinolune://play/a',
    });
    expect(File(picture).readAsBytesSync(), [1, 2, 3]);
    expect(episode['title'], 'The Show');
    expect(episode['line'], allOf(contains('1'), contains('2')));
    expect(episode['part'], .02);
    expect(episode['minutes'], 59);
    expect(episode['picture'], isNull, reason: 'it has none');
    expect(read('panel.json'), {
      'version': 1,
      'slot': 'shown',
      'library': 'ready',
    });
    // The link is one the app takes.
    final link = AppLink.fromArgument(episode['link']! as String);
    expect(link, isA<PlayLink>().having((l) => l.id, 'id', 'e1'));

    final before = episode['line'];
    await services.setLocale(const Locale('ru'));
    await until(() => titles()!.last['line'] != before);
  });

  test('three titles, the one watched last first', () async {
    final services = await demoServices(
      library: FakeLibrary.items(
        [for (var i = 0; i < 5; i++) _film('f$i')],
        progress: [for (var i = 0; i < 5; i++) _p('f$i', _hour ~/ 2, at: i)],
      ),
    );
    start(services);
    await until(() => titles() != null);
    expect(ids(), ['f4', 'f3', 'f2']);
  });

  test('a write only for a change, and never half a file', () async {
    final services = await demoServices(library: _library());
    start(services);
    await until(() => titles()?.first['picture'] != null);
    final text = titlesFile().readAsStringSync();
    // A reader that has the file open while the next one comes.
    final reader = titlesFile().openSync();
    addTearDown(reader.closeSync);
    final long = DateTime(2020);
    titlesFile().setLastModifiedSync(long);

    // A second further: the same minute and share.
    await services.library.saveProgress(_p('a', _hour ~/ 4 + 1000));
    await calm();
    expect(titlesFile().lastModifiedSync(), long);

    await services.library.saveProgress(_p('a', _hour ~/ 2));
    await until(() => titles()!.first['minutes'] == 30);
    expect(utf8.decode(reader.readSync(1 << 20)), text);
    expect(
      state.listSync(recursive: true).where((f) => f.path.endsWith('.new')),
      isEmpty,
    );
  });

  test('nothing unfinished, and a library without anything', () async {
    final services = await demoServices(library: _library());
    final panel = start(services);
    await until(() => pictures().isNotEmpty && titles() != null);
    await services.library.saveProgress(
      Progress(
        itemId: 'a',
        positionMs: _hour,
        durationMs: _hour,
        updatedAt: DateTime(2032),
        watched: true,
      ),
    );
    await until(() => titles() == null);
    expect(pictures(), isEmpty);
    expect((slot(), library()), ('shown', 'ready'));
    panel.dispose();

    final empty = await demoServices(empty: true);
    start(empty);
    await until(() => library() == 'empty');
    expect(titles(), isNull);
  });

  test('music alone is a library too', () async {
    final services = await demoServices(
      library: FakeLibrary.items([
        const LibraryItem(
          id: 't',
          kind: ItemKind.track,
          title: 'Song',
          filePath: '/media/t.flac',
        ),
      ]),
    );
    start(services);
    await until(() => library() != null);
    expect(library(), 'ready');
  });

  test('a title hidden from the row leaves with its picture', () async {
    final services = await demoServices(
      library: FakeLibrary.items(
        [_film('a', backdrop: 'https://img/a.jpg'), _film('b')],
        progress: [_p('a', _hour ~/ 4, at: 2), _p('b', _hour ~/ 4)],
      ),
    );
    start(services);
    await until(() => titles()?.first['picture'] != null);
    await services.continueHidden.hide(_film('a'), DateTime(2031, 1, 1, 0, 2));
    await until(() => '${ids()}' == '[b]');
    expect(pictures(), isEmpty);
  });

  test('a PIN and App Lock take the titles away at once', () async {
    final services = await demoServices(
      library: _library(),
      profiles: FakeProfiles(),
    );
    final control = services.profileControl;
    start(services);
    await until(() => pictures().isNotEmpty && titles() != null);

    await control.setPin(control.active!.id, '2468');
    // At once, not with the next write.
    expect(titles(), isNull);
    expect(pictures(), isEmpty);
    await services.library.saveProgress(_p('a', _hour ~/ 2, at: 9));
    await calm();
    expect(titles(), isNull);
    expect(pictures(), isEmpty);
    // The place on the panel stays, with the library in it.
    expect((slot(), library()), ('shown', 'ready'));

    await control.setPin(control.active!.id, null);
    await until(() => titles() != null);
  });

  test('App Lock of a profile without a PIN of its own', () async {
    final services = await demoServices(
      library: _library(),
      profiles: FakeProfiles(
        profiles: const [
          LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
          LibraryProfile(id: 2, syncId: 'p-sam', name: 'Sam', hasPin: true),
        ],
        pins: {2: '1234'},
      ),
    );
    start(services);
    await until(() => titles() != null);
    await services.profileControl.setAppLock(true);
    expect(titles(), isNull);
  });

  test('nothing of a child, and of a profile that only watches', () async {
    for (final profiles in [
      FakeProfiles.demo(kidActive: true),
      FakeProfiles(
        profiles: const [
          LibraryProfile(id: 2, syncId: 'p-sam', name: 'Sam'),
          LibraryProfile(id: 1, syncId: 'default', name: 'Alex', hasPin: true),
        ],
        pins: {1: '1234'},
      ),
    ]) {
      // What a grown-up left there.
      titlesFile().writeAsStringSync('{}');
      final prefs = MemoryPreferences();
      await prefs.write(Preferences.profileJustWatch('p-sam'), 'true');
      final services = await demoServices(
        library: _library(),
        profiles: profiles,
        preferences: prefs,
      );
      final panel = start(services);
      expect(titles(), isNull);
      await until(() => slot() == 'child');
      await calm();
      expect(titlesFile().existsSync(), isFalse);
      expect(pictures(), isEmpty);
      panel.dispose();
      File('${state.path}/panel.json').deleteSync();
    }
  });

  test('another profile: the titles of the first one go at once', () async {
    final services = await demoServices(
      library: _library(),
      profiles: FakeProfiles(
        profiles: const [
          LibraryProfile(id: 1, syncId: 'default', name: 'Alex'),
          LibraryProfile(id: 2, syncId: 'p-sam', name: 'Sam', isKid: true),
          LibraryProfile(id: 3, syncId: 'p-eve', name: 'Eve', hasPin: true),
        ],
        pins: {3: '1234'},
      ),
    );
    final control = services.profileControl;
    start(services);
    await until(() => titles() != null);
    await control.switchTo(control.all[1]);
    expect(control.active!.name, 'Sam');
    expect(titles(), isNull);
    await until(() => slot() == 'child');
    expect(titles(), isNull);
  });

  test('the switch: off, kept, and on again', () async {
    final prefs = MemoryPreferences();
    final services = await demoServices(
      library: _library(),
      preferences: prefs,
    );
    start(services);
    await until(() => titles() != null);
    await services.setDesktopPanel(false);
    expect(titles(), isNull);
    await until(() => slot() == 'off');
    await services.library.saveProgress(_p('a', _hour ~/ 2));
    await calm();
    expect(titles(), isNull);
    final again = await demoServices(library: _library(), preferences: prefs);
    expect(again.desktopPanel.value, isFalse);
    await services.setDesktopPanel(true);
    await until(() => slot() == 'shown' && titles() != null);
  });

  test('the next start keeps what is there and true', () async {
    final first = start(await demoServices(library: _library()));
    await until(() => titles()?.first['picture'] != null);
    final text = titlesFile().readAsStringSync();
    // The app is closed: nothing of it runs on, the file stays.
    final copy = Directory('${state.path}-kept');
    addTearDown(() => copy.deleteSync(recursive: true));
    Process.runSync('cp', ['-a', state.path, copy.path]);
    first.dispose();
    expect(titles(), isNull, reason: 'the library is left');
    state.deleteSync(recursive: true);
    Process.runSync('cp', ['-a', copy.path, state.path]);

    final long = DateTime(2020);
    titlesFile().setLastModifiedSync(long);
    var drawn = 0;
    start(
      await demoServices(library: _library()),
      picture: (_) async {
        drawn++;
        return null;
      },
    );
    expect(titlesFile().readAsStringSync(), text);
    await calm();
    expect(titlesFile().readAsStringSync(), text);
    expect(titlesFile().lastModifiedSync(), long);
    expect(drawn, 0);
  });

  test('a picture that cannot be had is asked for once', () async {
    var asked = 0;
    final services = await demoServices(library: _library());
    start(
      services,
      picture: (_) async {
        asked++;
        return null;
      },
    );
    await until(() => titles() != null);
    await services.library.saveProgress(_p('a', _hour ~/ 2));
    await until(() => titles()!.first['minutes'] == 30);
    await services.library.saveProgress(_p('a', _hour ~/ 3));
    await until(() => titles()!.first['minutes'] == 40);
    expect(titles()!.first['picture'], isNull);
    expect(asked, 1);
  });

  testWidgets('the picture is 16:9', (t) async {
    final services = await t.runAsync(
      () => demoServices(
        library: FakeLibrary.items(
          [_film('a', backdrop: 'demo:a')],
          progress: [_p('a', _hour ~/ 4)],
        ),
      ),
    );
    final panel = DesktopPanel(
      services!,
      folder: state,
      supported: true,
      delay: Duration.zero,
    );
    await t.runAsync(() async {
      panel.start();
      await until(() => titles()?.first['picture'] != null);
    });
    final png = File(titles()!.first['picture']! as String).readAsBytesSync();
    final size = ByteData.sublistView(png, 16, 24);
    expect(size.getUint32(0), DesktopPanel.pictureWidth);
    expect(size.getUint32(4), DesktopPanel.pictureHeight);
    panel.dispose();
  });

  test('only where Plasma has an applet of Kinolune', () {
    bool has() => DesktopPanel.hasApplets({
      'HOME': state.path,
      'XDG_DATA_DIRS': '${state.path}/other:${state.path}/share',
    });
    void applet(String id) =>
        Directory('${state.path}/share/plasma/plasmoids/$id')
            .createSync(recursive: true);
    expect(has(), isFalse);
    applet('org.kde.plasma.clock');
    expect(has(), isFalse);
    applet('org.kinolune.film');
    expect(has(), isTrue);
  });

  for (final here in [true, false]) {
    testWidgets('the switch is ${here ? '' : 'not '}in the settings', (
      t,
    ) async {
      DesktopPanel.debugPresent = here;
      addTearDown(() => DesktopPanel.debugPresent = null);
      final services = await demoServices();
      setSurface(t, const Size(1440, 2400));
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.desktop,
          section: Section.settings,
        ),
      );
      await settle(t, 8);
      await openSettingsGroup(t, 'interface');
      await settle(t, 2);
      expect(
        find.byKey(const ValueKey('settings-watched-last')),
        findsOneWidget,
      );
      final tile = find.byKey(const ValueKey('settings-desktop-panel'));
      expect(tile, here ? findsOneWidget : findsNothing);
      if (!here) return;
      await t.tap(tile);
      await settle(t, 3);
      expect(services.desktopPanel.value, isFalse);
    });
  }
}
