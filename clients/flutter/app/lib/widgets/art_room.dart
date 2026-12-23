// SPDX-License-Identifier: MPL-2.0
//
// The art of a title as the lamp of its page (DSN-053): what KRoomSource
// needs to know of a backdrop, a poster or the demo library's drawn art.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaRoomField;

import '../theme/kinolune_theme.dart';
import '../theme/room.dart';
import 'artwork.dart';
import 'artwork_image.dart';

class ArtRoomSource extends StatelessWidget {
  const ArtRoomSource({
    super.key,
    required this.backdropUrl,
    required this.posterUrl,
    required this.seed,
    required this.child,
  });

  final String? backdropUrl;
  final String? posterUrl;

  /// The title, for art without a file.
  final String seed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    String? usable(String? u) => u == null || u.isEmpty ? null : u;
    final url = usable(backdropUrl) ?? usable(posterUrl);
    if (url == null || url.startsWith(kDemoArtScheme)) {
      // Drawn art has its own colour; without any the room is lit by the
      // grey of the placeholder.
      final colour = url == null
          ? KColors.bgElevated2
          : generatedArtColour(seed);
      return KRoomSource(
        art: colour,
        peek: (aspect) => PaRoomField.peek(colour, aspect),
        load: (aspect) => PaRoomField.solid(colour, aspect),
        child: child,
      );
    }
    // The file the hero shows, so nothing more is downloaded.
    final width = decodeWidth(context, MediaQuery.sizeOf(context).width);
    return KRoomSource(
      art: url,
      peek: (aspect) => PaRoomField.peek(url, aspect),
      load: (aspect) =>
          PaRoomField.load(url, artworkSource(url, width: width), aspect),
      child: child,
    );
  }
}
