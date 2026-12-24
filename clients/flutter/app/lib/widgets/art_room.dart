// SPDX-License-Identifier: MPL-2.0
//
// The art of a title as the lamp of its page (DSN-053): what KRoomSource
// needs to know of a backdrop, a poster or the demo library's drawn art.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaArtGlare, PaRoomField;

import '../theme/kinolune_theme.dart';
import '../theme/room.dart';
import 'artwork.dart';
import 'artwork_image.dart';
import 'hero_scrim.dart';

class ArtRoomSource extends StatefulWidget {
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

  /// The file the hero shows; null: the art is drawn.
  String? get _url {
    String? usable(String? u) => u == null || u.isEmpty ? null : u;
    final url = usable(backdropUrl) ?? usable(posterUrl);
    return url == null || url.startsWith(kDemoArtScheme) ? null : url;
  }

  /// Drawn art has its own colour; without any the room is lit by the grey
  /// of the placeholder.
  Color get _colour => (backdropUrl ?? posterUrl ?? '').isEmpty
      ? KColors.bgElevated2
      : generatedArtColour(seed);

  @override
  State<ArtRoomSource> createState() => _ArtRoomSourceState();
}

class _ArtRoomSourceState extends State<ArtRoomSource> {
  /// How bright the picture is under the words ([HeroScrim]). The last one
  /// stays until the next is measured.
  PaArtGlare _glare = PaArtGlare.unknown;

  /// At the size the hero asks for: a file kept on disk is not downloaded
  /// again (one from this computer is read once more, decoded small).
  ImageProvider _image(String url) => artworkSource(
    url,
    width: decodeWidth(context, MediaQuery.sizeOf(context).width),
  );

  void _measure() {
    final url = widget._url;
    if (url == null) {
      final v = widget._colour.computeLuminance();
      final s = v <= 0 ? 0.0 : math.pow(v, 1 / 2.2).toDouble();
      _glare = PaArtGlare(start: s, all: s);
      return;
    }
    final known = PaArtGlare.peek(url);
    if (known != null) {
      _glare = known;
      return;
    }
    unawaited(
      PaArtGlare.load(url, _image(url)).then((g) {
        if (mounted && widget._url == url) setState(() => _glare = g);
      }),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _measure();
  }

  @override
  void didUpdateWidget(ArtRoomSource old) {
    super.didUpdateWidget(old);
    if (old._url != widget._url || old.seed != widget.seed) _measure();
  }

  @override
  Widget build(BuildContext context) {
    final child = HeroGlare(glare: _glare, child: widget.child);
    final url = widget._url;
    if (url == null) {
      final colour = widget._colour;
      return KRoomSource(
        art: colour,
        peek: (aspect) => PaRoomField.peek(colour, aspect, roomCeiling),
        load: (aspect) => PaRoomField.solid(colour, aspect, roomCeiling),
        child: child,
      );
    }
    return KRoomSource(
      art: url,
      peek: (aspect) => PaRoomField.peek(url, aspect, roomCeiling),
      load: (aspect) => PaRoomField.load(url, _image(url), aspect, roomCeiling),
      child: child,
    );
  }
}

/// Something of one [colour] as the lamp of its page (DSN-054): a person's
/// disc, the glass moon of a page without films. The same source of light as
/// a film's, only its picture is one colour.
class ColourRoomSource extends StatelessWidget {
  const ColourRoomSource({
    super.key,
    required this.colour,
    required this.child,
    this.place,
  });

  final Color colour;

  /// Another place in the page is another light: it is cross-faded there
  /// instead of jumping after its lamp.
  final Object? place;
  final Widget child;

  @override
  Widget build(BuildContext context) => KRoomSource(
    art: (colour, place),
    peek: (aspect) => PaRoomField.peek(colour, aspect, roomCeiling),
    load: (aspect) => PaRoomField.solid(colour, aspect, roomCeiling),
    child: child,
  );
}
