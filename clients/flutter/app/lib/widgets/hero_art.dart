// SPDX-License-Identifier: MPL-2.0
//
// BUG-083: the art of the big shelf at the top of Home. A wide backdrop
// fills it as before; a square or tall picture (a poster or a square
// still where TMDB has no backdrop) is not stretched over the shelf any
// more: it stands whole on the end side over a blurred, darkened copy of
// itself. Without any picture, the brand placeholder.

import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';
import 'artwork.dart';
import 'artwork_image.dart';

/// Pictures at least this much wider than tall fill the shelf.
const kHeroWideAspect = 1.4;

/// The art of the Home shelf for [backdropUrl], else [posterUrl].
class HeroArt extends StatelessWidget {
  const HeroArt({
    super.key,
    required this.backdropUrl,
    required this.posterUrl,
    required this.seed,
    this.providerOf,
  });

  final String? backdropUrl;
  final String? posterUrl;
  final String seed;

  /// The image of a URL; tests pass memory images.
  final ImageProvider Function(String url, int? width)? providerOf;

  @override
  Widget build(BuildContext context) {
    String? usable(String? u) => u == null || u.isEmpty ? null : u;
    final backdrop = usable(backdropUrl);
    final poster = usable(posterUrl);
    final url = backdrop ?? poster;
    // Demo art and no art at all: as before.
    if (url == null || url.startsWith(kDemoArtScheme)) {
      return Artwork(url: url, seed: seed, style: ArtStyle.backdrop);
    }
    return LayoutBuilder(
      builder: (context, c) {
        final width = decodeWidth(context, c.maxWidth);
        final provider =
            providerOf?.call(url, width) ?? artworkProvider(url, width: width);
        return _SizedArt(
          provider: provider,
          // A poster alone is narrow for sure; a backdrop is measured.
          narrow: backdrop == null ? true : null,
          seed: seed,
        );
      },
    );
  }
}

class _SizedArt extends StatefulWidget {
  const _SizedArt({
    required this.provider,
    required this.narrow,
    required this.seed,
  });

  final ImageProvider provider;

  /// Known shape; null: from the decoded size.
  final bool? narrow;
  final String seed;

  @override
  State<_SizedArt> createState() => _SizedArtState();
}

class _SizedArtState extends State<_SizedArt> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener(_onImage, onError: _onError);
  double? _aspect;
  bool _failed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(_SizedArt old) {
    super.didUpdateWidget(old);
    if (old.provider != widget.provider) {
      _aspect = null;
      _failed = false;
      _resolve();
    }
  }

  void _resolve() {
    final stream = widget.provider.resolve(
      createLocalImageConfiguration(context),
    );
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  void _onImage(ImageInfo info, bool _) {
    final w = info.image.width, h = info.image.height;
    info.dispose();
    if (!mounted || h == 0) return;
    final aspect = w / h;
    if (aspect != _aspect) setState(() => _aspect = aspect);
  }

  void _onError(Object _, StackTrace? _) {
    if (mounted) setState(() => _failed = true);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Artwork(url: null, seed: widget.seed, style: ArtStyle.backdrop);
    }
    Widget image(BoxFit fit, {Alignment align = Alignment.center}) => Image(
      image: widget.provider,
      fit: fit,
      alignment: align,
      excludeFromSemantics: true,
      gaplessPlayback: true,
    );
    final aspect = _aspect;
    final narrow =
        widget.narrow ?? (aspect == null ? null : aspect < kHeroWideAspect);
    // Measuring, or wide: fills the shelf as before.
    if (narrow != true) return image(BoxFit.cover);
    final d = KDensity.of(context);
    return Stack(
      key: const ValueKey('hero-art-narrow'),
      fit: StackFit.expand,
      children: [
        ClipRect(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: 32, sigmaY: 32),
            child: image(BoxFit.cover),
          ),
        ),
        ColoredBox(color: KColors.bgBase.withValues(alpha: .55)),
        // The picture whole, on the end side, clear of the title on the
        // start side and of the fade at the bottom.
        Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            0,
            d.safeTop(context) + 16,
            d.pageInsets.right + 8,
            48,
          ),
          // At most 42 % of the width: the title keeps its side.
          child: LayoutBuilder(
            builder: (context, c) => Align(
              alignment: AlignmentDirectional.centerEnd,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: c.maxWidth * .42),
                child: AspectRatio(
                  aspectRatio: aspect ?? 2 / 3,
                  child: ClipRRect(
                    key: const ValueKey('hero-art-picture'),
                    borderRadius: BorderRadius.circular(12),
                    child: image(BoxFit.cover),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
