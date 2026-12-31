// SPDX-License-Identifier: MPL-2.0
//
// PKG-013: the demo of a store build plays bundled clips; a build without
// them keeps the demo of pictures; a banner leads out of the demo.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/build_info.dart';
import 'package:kinolune/fakes/demo_clips.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _en = lookupAppLocalizations(const Locale('en'));

const _json = {
  'clips': [
    {
      'id': 'demo-a',
      'file': 'a.mp4',
      'title': 'Sample clip',
      'year': 2020,
      'seconds': 50,
      'overview': 'About the clip.',
      'director': 'A Person',
      'genres': ['Short'],
      'poster': 'p.jpg',
      'backdrop': 'b.jpg',
      'attribution': '(c) Someone, CC BY 4.0',
    },
    {
      'id': 'demo-b',
      'file': 'not-made.mp4',
      'title': 'Not in this build',
      'year': 2020,
      'seconds': 50,
      'overview': 'x',
      'director': 'x',
      'genres': <String>[],
      'poster': 'p.jpg',
      'backdrop': 'b.jpg',
      'attribution': 'x',
    },
  ],
};

class _Bundle extends CachingAssetBundle {
  _Bundle(this.files);

  final Map<String, Uint8List> files;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage({
        for (final f in files.keys) f: <Object>[],
      })!;
    }
    return ByteData.sublistView(files[key]!);
  }
}

_Bundle _bundle({bool withClip = true}) => _Bundle({
  'assets/demo-clips/clips.json': utf8.encode(jsonEncode(_json)),
  if (withClip) 'assets/demo-clips/a.mp4': Uint8List.fromList([1, 2, 3]),
});

/// Clips without files, for the widget tests.
class _Clips extends DemoClips {
  const _Clips(this.item);

  final LibraryItem? item;

  @override
  Future<FakeLibrary?> library() async =>
      item == null ? null : FakeLibrary.items([item!]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only the clips of this build, unpacked whole', () async {
    final dir = await Directory.systemTemp.createTemp('demo-clips');
    addTearDown(() => dir.delete(recursive: true));
    final clips = DemoClips(bundle: _bundle(), directory: () async => dir);
    final library = (await clips.library())!;
    final item = (await library.movies().first).single;
    expect(item.title, 'Sample clip');
    expect(File(item.playbackUri).readAsBytesSync(), [1, 2, 3]);
    expect(item.overview, contains('CC BY 4.0'));
    expect((await library.details('demo-a')).credits.single.name, 'A Person');
    // A cut file is written again.
    File(item.playbackUri).writeAsBytesSync([1]);
    await clips.library();
    expect(File(item.playbackUri).readAsBytesSync(), [1, 2, 3]);
  });

  test('no clip in the build: no library of clips', () async {
    expect(await DemoClips(bundle: _bundle(withClip: false)).library(), isNull);
  });

  test('the committed list is read', () {
    final json = jsonDecode(
      File('assets/demo-clips/clips.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final c in (json['clips'] as List).cast<Map<String, dynamic>>()) {
      final clip = DemoClip.fromJson(c);
      expect(clip.attribution, contains('CC'));
      for (final picture in [clip.poster, clip.backdrop]) {
        expect(File('assets/demo-films/$picture').existsSync(), isTrue);
      }
    }
  });

  for (final withClips in [true, false]) {
    testWidgets('into the demo and out again, clips: $withClips', (t) async {
      setSurface(t, const Size(1280, 900));
      const build = BuildInfo(coreVersion: '1.2.3');
      final own = AppServices(
        library: FakeLibrary(scanStepDelay: Duration.zero),
        secureStore: MemorySecureStore(),
        preferences: MemoryPreferences(),
        playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
        buildInfo: build,
      );
      await own.init();
      await t.pumpWidget(
        KinoluneApp(
          services: own,
          formFactor: FormFactor.desktop,
          demoClips: _Clips(
            withClips
                ? const LibraryItem(
                    id: 'demo-a',
                    kind: ItemKind.movie,
                    title: 'Sample clip',
                    filePath: '/cache/a.mp4',
                  )
                : null,
          ),
        ),
      );
      await settle(t);
      final demo = find.byKey(const ValueKey('onboarding-demo'));
      await t.ensureVisible(demo);
      await settle(t, 2);
      await t.tap(demo);
      await settle(t);
      expect(find.byType(AppShell), findsOneWidget);
      expect(find.byKey(const ValueKey('demo-banner')), findsOneWidget);
      expect(find.text(_en.demoBanner), findsOneWidget);
      final shown = Services.read(t.element(find.byType(AppShell)));
      expect(
        await shown.library.movies().first,
        withClips ? hasLength(1) : hasLength(greaterThan(1)),
      );
      expect(shown.personal, withClips ? isNull : isNotNull);
      expect(shown.buildInfo, same(build), reason: 'BUG-347');
      // BUG-604: a screen reader finds the way out.
      final semantics = t.ensureSemantics();
      await t.pump();
      expect(find.semantics.byLabel(_en.demoLeave), findsOne);
      semantics.dispose();

      await t.tap(find.byKey(const ValueKey('demo-leave')));
      await settle(t);
      expect(find.byKey(const ValueKey('demo-banner')), findsNothing);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      expect(await own.library.sources(), isEmpty);
    });
  }

  Future<void> openDemo(WidgetTester t, FormFactor ff) async {
    final own = AppServices(
      library: FakeLibrary(scanStepDelay: Duration.zero),
      secureStore: MemorySecureStore(),
      preferences: MemoryPreferences(),
      playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    );
    await own.init();
    await t.pumpWidget(
      KinoluneApp(
        services: own,
        formFactor: ff,
        demoClips: const _Clips(
          LibraryItem(
            id: 'demo-a',
            kind: ItemKind.movie,
            title: 'Sample clip',
            filePath: '/cache/a.mp4',
          ),
        ),
      ),
    );
    await settle(t);
    final demo = find.byKey(const ValueKey('onboarding-demo'));
    await t.ensureVisible(demo);
    await settle(t, 2);
    await t.tap(demo);
    await settle(t);
    expect(find.byKey(const ValueKey('demo-banner')), findsOneWidget);
  }

  testWidgets('a remote reaches the way out: Up from the top edge', (t) async {
    setSurface(t, const Size(1920, 1080));
    await openDemo(t, FormFactor.tv);
    bool onLeave() =>
        FocusManager.instance.primaryFocus?.debugLabel == 'demo leave';
    // The first arrow gives an element of the page the focus.
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    expect(onLeave(), isFalse);
    for (var i = 0; i < 12 && !onLeave(); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowUp);
    }
    expect(onLeave(), isTrue);
    // Down goes back to the page.
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    expect(onLeave(), isFalse);
    for (var i = 0; i < 12 && !onLeave(); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowUp);
    }
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t);
    expect(find.byType(OnboardingScreen), findsOneWidget);
  });

  testWidgets('no broken sources in the demo, a way out instead (BUG-603)', (
    t,
  ) async {
    setSurface(t, const Size(390, 844));
    await openDemo(t, FormFactor.phone);
    BuildContext shell() => t.element(find.byType(AppShell));
    unawaited(showAddSourceDialog(shell()));
    await settle(t);
    expect(find.text(_en.demoOwnText), findsOneWidget);
    await t.tap(find.text(_en.commonCancel));
    await settle(t);
    unawaited(
      Navigator.of(shell())
          .push(MaterialPageRoute<void>(builder: (_) => const SourcesScreen())),
    );
    await settle(t);
    expect(find.text(_en.demoOwnTitle), findsOneWidget);
    expect(find.text(_en.sourcesStatusOffline), findsNothing);
    await t.tap(find.byKey(const ValueKey('sources-leave-demo')));
    await settle(t);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('demo-banner')), findsNothing);
  });

  testWidgets('the page under the banner does not pad for the clock again', (
    t,
  ) async {
    setSurface(t, const Size(390, 844));
    t.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    t.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
    await openDemo(t, FormFactor.phone);
    final page = MediaQuery.paddingOf(t.element(find.byType(AppShell)));
    expect(page.top, 0);
    expect(page.bottom, 34);
  });
}
