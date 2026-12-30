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
import '../tv_mode/tv_light_controller.dart';
import '../tv_mode/tv_root.dart';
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
    this.ceiling,
    this.settle,
  });

  /// [KRoomSource.settle].
  final Duration? settle;

  /// The brightest light the page takes; null: [roomCeiling]. A page whose
  /// words are all large or nearly white may be lit more (what is playing).
  final double? ceiling;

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

  /// DSN-061: what the page asks the light of the TV mode for.
  late final _place = _boxOnCanvas;

  Rect? _boxOnCanvas() {
    if (!mounted) return null;
    final box = context.findRenderObject();
    final canvas = context
        .findAncestorStateOfType<TvRootState>()
        ?.context
        .findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize || canvas == null) {
      return null;
    }
    return box.localToGlobal(Offset.zero, ancestor: canvas) & box.size;
  }

  @override
  Widget build(BuildContext context) => TvLightSource(
    ask: TvLightAsk(
      art: TvLightArt(
        backdropUrl: widget.backdropUrl,
        posterUrl: widget.posterUrl,
        seed: widget.seed,
      ),
      kind: TvLightKind.picture,
      place: _place,
    ),
    child: _room(context),
  );

  Widget _room(BuildContext context) {
    final child = HeroGlare(glare: _glare, child: widget.child);
    final url = widget._url;
    final ceiling = widget.ceiling ?? roomCeiling;
    // The same picture under another ceiling is another light.
    Object art(Object of) => widget.ceiling == null ? of : (of, ceiling);
    if (url == null) {
      final colour = widget._colour;
      return KRoomSource(
        art: art(colour),
        peek: (aspect) => PaRoomField.peek(colour, aspect, ceiling),
        load: (aspect) => PaRoomField.solid(colour, aspect, ceiling),
        settle: widget.settle,
        child: child,
      );
    }
    return KRoomSource(
      art: art(url),
      peek: (aspect) => PaRoomField.peek(url, aspect, ceiling),
      load: (aspect) => PaRoomField.load(url, _image(url), aspect, ceiling),
      settle: widget.settle,
      child: child,
    );
  }
}

/// Something of one [colour] as the lamp of its page (DSN-054): a person's
/// disc, the glass moon of a page without films. The same room as a film's,
/// only the lamp is small and round.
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
    peek: (aspect) => PaRoomField.peekLamp(colour, aspect, roomCeiling),
    load: (aspect) => PaRoomField.lamp(colour, aspect, roomCeiling),
    child: child,
  );
}
