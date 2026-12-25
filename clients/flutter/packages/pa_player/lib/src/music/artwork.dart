// SPDX-License-Identifier: MPL-2.0
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaRoomField;

import '../play_request.dart';
import '../ui/tokens.dart';

/// Album art from [PlayRequest.artworkUri] (file or http). A track without
/// one gets the cover the app draws for it ([drawn]), else a quiet
/// placeholder tinted from the album or the title.
class Artwork extends StatelessWidget {
  const Artwork({super.key, required this.request, this.size, this.radius = 8});

  final PlayRequest? request;
  final double? size;
  final double radius;

  /// The app's own cover for a track without art, the one its album has in
  /// the library (DSN-054), and the colour of its light. Set by the app
  /// beside [PaTokens.palette].
  static Widget Function(PlayRequest request)? drawn;
  static Color Function(PlayRequest request)? drawnColour;

  static ImageProvider? providerFor(PlayRequest? r) =>
      providerOf(r?.artworkUri);

  /// The picture at [uri]; null without one the player can read.
  static ImageProvider? providerOf(String? uri) {
    if (uri == null || uri.isEmpty) return null;
    if (uri.startsWith('http://') || uri.startsWith('https://')) {
      return NetworkImage(uri);
    }
    if (uri.startsWith('file://')) {
      return FileImage(File.fromUri(Uri.parse(uri)));
    }
    // Another scheme (the demo library draws its covers); a drive letter is
    // not one.
    if (RegExp(r'^[a-z][a-z0-9+.-]+:', caseSensitive: false).hasMatch(uri)) {
      return null;
    }
    return FileImage(File(uri));
  }

  @override
  Widget build(BuildContext context) {
    final r = request;
    final provider = providerFor(r);
    final own = r == null ? null : drawn?.call(r);
    final placeholder = own ?? _Placeholder(seed: r?.album ?? r?.title ?? '');
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: AspectRatio(
          aspectRatio: 1,
          child: provider == null
              ? placeholder
              : Image(
                  image: provider,
                  // Its title stands next to it.
                  excludeFromSemantics: true,
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.medium,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => placeholder,
                ),
        ),
      ),
    );
  }
}

/// The colour a cover shines with, for a surface it warms (DSN-054): the
/// light the room takes from the same picture, or [drawn] for one without a
/// file. Transparent until it is known.
class CoverColour extends StatefulWidget {
  const CoverColour({
    super.key,
    required this.uri,
    required this.drawn,
    required this.builder,
  });

  final String? uri;
  final Color drawn;
  final Widget Function(BuildContext context, Color colour) builder;

  @override
  State<CoverColour> createState() => _CoverColourState();
}

class _CoverColourState extends State<CoverColour> {
  static const _ceiling = .03;
  Color? _colour;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  @override
  void didUpdateWidget(CoverColour old) {
    super.didUpdateWidget(old);
    if (old.uri != widget.uri) _measure();
  }

  void _measure() {
    final uri = widget.uri;
    final image = Artwork.providerOf(uri);
    if (uri == null || image == null) {
      _colour = null;
      return;
    }
    final known = PaRoomField.peek(uri, 1, _ceiling);
    if (known != null) {
      _colour = known.mean;
      return;
    }
    // The colour of the last cover stays until this one is known.
    PaRoomField.load(uri, image, 1, _ceiling).then((f) {
      if (mounted && widget.uri == uri) setState(() => _colour = f?.mean);
    });
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _colour ?? widget.drawn);
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.seed});
  final String seed;

  @override
  Widget build(BuildContext context) {
    final hue = (seed.hashCode % 360).abs().toDouble();
    final a = HSLColor.fromAHSL(1, hue, 0.3, 0.3).toColor();
    final b = HSLColor.fromAHSL(1, (hue + 24) % 360, 0.34, 0.12).toColor();
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [a, b],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, c) => Icon(
          Icons.music_note_rounded,
          color: PaTokens.text.withValues(alpha: 0.5),
          size: c.biggest.shortestSide * 0.36,
        ),
      ),
    );
  }
}
