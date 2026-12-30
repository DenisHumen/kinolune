// SPDX-License-Identifier: MPL-2.0
//
// The covers of the player in the app's hand (DSN-054): a track without a
// picture has the cover its album has in the library, on every size of the
// player, and the room is lit by it.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaRoomField;
import 'package:pa_player/pa_player.dart' as player;

import '../../features/music/music_queue_store.dart' show coverSeedOf;
import '../../theme/kinolune_theme.dart';
import '../../widgets/art_room.dart';
import '../../widgets/artwork.dart';

/// Gives the player the app's drawn covers.
void usePlayerCovers() {
  player.Artwork.drawn = (r) =>
      GeneratedArt(seed: coverSeedOf(r), style: ArtStyle.album);
  player.Artwork.drawnColour = (r) => generatedArtColour(coverSeedOf(r));
}

/// The light of what is playing. Its page has only large and nearly white
/// words, so the room may be lit more than a page of small grey ones: the
/// ceiling is worked out for those words, as [PaRoomField.ceilingFor] does.
class PlayingRoom extends StatelessWidget {
  const PlayingRoom({
    super.key,
    required this.url,
    required this.seed,
    required this.child,
  });

  final String? url;
  final String seed;
  final Widget child;

  static double get ceiling => _ceiling ??= PaRoomField.ceilingFor(
    KColors.bgBase,
    [(KColors.onArt.withValues(alpha: .76), Colors.transparent)],
    most: .075,
  );
  static double? _ceiling;

  /// Another track, another light.
  static const settle = Duration(milliseconds: 900);

  @override
  Widget build(BuildContext context) => ArtRoomSource(
    backdropUrl: null,
    posterUrl: (url ?? '').isEmpty ? kDemoArtScheme : url,
    seed: seed,
    ceiling: ceiling,
    settle: settle,
    child: child,
  );
}
