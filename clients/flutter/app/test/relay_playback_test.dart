// SPDX-License-Identifier: MPL-2.0
//
// BUG-726: through a relay a film of the own server plays as the file with
// its other qualities, also when the server has a ready copy at the relay
// cap: the copy has one audio track, no subtitles and no lower quality.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen, PlayerScreenState;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _film = LibraryItem(
  id: 'm1',
  kind: ItemKind.movie,
  title: 'Film',
  year: 2021,
  filePath: '/media/Movies/Film (2021).mkv',
);

class _Live implements LiveQuality {
  @override
  int? get fileKbps => 20000;

  @override
  Future<ServerWay> way() async => const ServerWay(away: true);

  @override
  Future<String?> playlist(int kbps, {int? audio, int? subtitle}) async => null;
}

/// The own server behind a relay, with a ready copy of the film.
class _RelayLibrary extends FakeLibrary implements LibraryRemoteAccess {
  _RelayLibrary() : super.items(const [_film]);

  int copiesAsked = 0;

  @override
  Future<RelayPlay?> relayPlay(LibraryItem item) async {
    copiesAsked++;
    return const RelayPlay(
      relayed: true,
      maxBitrateKbps: 4000,
      uri: '/media/copy.mp4',
    );
  }

  @override
  Future<LiveQuality?> liveQuality(LibraryItem item) async => _Live();

  @override
  Future<void> networkChanged() async {}
}

void main() {
  testWidgets('the file plays with its qualities, not the ready copy', (
    t,
  ) async {
    setSurface(t, const Size(1280, 800));
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 90),
    );
    final library = _RelayLibrary();
    final services = AppServices(
      library: library,
      secureStore: MemorySecureStore(),
      playerEngineFactory: ({bool video = true}) => engine,
    );
    await services.init();
    await t.pumpWidget(testApp(services));
    await settle(t);
    playVideo(t.element(find.byType(Scaffold).first), _film);
    await settle(t);

    expect(engine.uris, [_film.playbackUri]);
    final request = t
        .state<PlayerScreenState>(find.byType(PlayerScreen))
        .request;
    expect(request.quality?.fileKbps, 20000);
    expect(library.copiesAsked, 0, reason: 'the server makes no copy either');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
