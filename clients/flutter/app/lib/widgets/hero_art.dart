// SPDX-License-Identifier: MPL-2.0
//
// The art of the big hero at the top of Home and of a Detail page.
//
// BUG-083: a square or tall picture (a poster where TMDB has no backdrop)
// is not stretched over the hero. DSN-040: the art goes edge to edge at any
// window shape. A picture as wide as the hero (or a little narrower: it may
// be zoomed up to [kHeroMaxZoom]) covers it. A narrower one — a poster, or
// a 16:9 backdrop on an ultrawide 21:9 or 32:9 screen — keeps its size and
// the hero is continued on both sides with the picture's own colours: the
// average colour of its outermost columns row by row, stretched outwards
// and sinking into its palette's ambient colour and the page; the
// picture's sides dissolve into that extension, no hard edge. Without any
// picture, the brand placeholder.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../theme/kinolune_theme.dart';
import 'art_edges.dart';
import 'artwork.dart';
import 'artwork_image.dart';
import 'hero_stretch.dart';

/// Pictures at least this much wider than tall are backdrops.
const kHeroWideAspect = 1.4;

/// A backdrop may be zoomed this much over the hero's height to cover it:
/// a 16:9 picture covers every 16:9 and 16:10 window (the hero is about
/// three times wider than tall there), and is continued on 21:9 and wider.
const kHeroMaxZoom = 1.7;

/// A backdrop that still misses at most this share of the hero's width at
/// [kHeroMaxZoom] is zoomed a little more to cover it (a maximised 16:9
/// window with a taskbar): a thin extension is not worth it.
const kHeroCoverGap = .1;

/// A fading side of a picture is at most this share of its width…
const kHeroFeatherShare = .28;

/// …and at most this many times the gap it fades into: a picture that
/// misses the hero by a little loses only a little of its side.
const kHeroFeatherPerGap = 1.5;

/// A poster is shown almost whole: zoomed this much at most.
const kHeroNarrowMaxZoom = 1.08;

/// Where a picture narrower than the hero stands: a bit towards the end
/// side, clear of the title on the start side (-1 start, 0 centre, 1 end).
const kHeroArtAlignX = .6;

/// What part of a zoomed picture stays: its upper part (faces, the sky),
/// the bottom fades into the page anyway.
const kHeroArtAlignY = -.4;

/// One picture the hero can show, with its size when known.
@immutable
class ArtCandidate {
  const ArtCandidate(this.url, {this.width, this.height});

  final String url;
  final int? width;
  final int? height;

  /// Width over height; a backdrop of unknown size counts as 16:9.
  double get aspect {
    final w = width, h = height;
    return w != null && h != null && w > 0 && h > 0 ? w / h : 16 / 9;
  }
}

/// The backdrop of [candidates] whose shape is closest to a hero of
/// [viewportAspect] (on a log scale: 2:1 is as far from 1:1 as from 4:1);
/// the first of equals. Null when there is none.
String? pickBackdrop(List<ArtCandidate> candidates, double viewportAspect) {
  ArtCandidate? best;
  var bestDistance = double.infinity;
  final target = math.log(math.max(viewportAspect, .01));
  for (final c in candidates) {
    if (c.url.isEmpty) continue;
    final d = (math.log(c.aspect) - target).abs();
    if (d < bestDistance - 1e-9) {
      best = c;
      bestDistance = d;
    }
  }
  return best?.url;
}

/// The rectangle a picture of [aspect] takes in a hero of [box]: covering
/// it when zooming at most [maxZoom] over the height allows (or when what
/// would stay uncovered is at most [coverGap] of the width), else as tall
/// as allowed and placed by [alignX] (the rest is the extension).
Rect heroArtRect(
  Size box,
  double aspect, {
  double maxZoom = kHeroMaxZoom,
  double alignX = kHeroArtAlignX,
  double alignY = kHeroArtAlignY,
  double coverGap = kHeroCoverGap,
}) {
  final w = box.width, h = box.height;
  if (w <= 0 || h <= 0 || aspect <= 0) return Offset.zero & box;
  final cover = math.max(w / aspect, h);
  var allowed = h * maxZoom;
  if (w - allowed * aspect <= w * coverGap) allowed = math.max(allowed, cover);
  final height = math.min(cover, allowed);
  final width = height * aspect;
  final top = (h - height) * (alignY + 1) / 2;
  // Covering: centred across (the crop is even on both sides).
  final left = width >= w - .5
      ? (w - width) / 2
      : (w - width) * (alignX + 1) / 2;
  return Rect.fromLTWH(left, top, width, height);
}

/// How wide the fading start and end sides of a picture standing in
/// [rect] of a hero of [box] are (0: that side touches the hero's edge):
/// [kHeroFeatherShare] of the picture, but no more than
/// [kHeroFeatherPerGap] times the gap on that side.
({double start, double end}) heroFeather(Rect rect, Size box) {
  double side(double gap) => gap <= .5
      ? 0
      : math.min(rect.width * kHeroFeatherShare, gap * kHeroFeatherPerGap);
  return (start: side(rect.left), end: side(box.width - rect.right));
}

/// The art of a hero for [backdropUrl] (or the backdrop of [backdrops]
/// whose shape fits best), else [posterUrl].
class HeroArt extends StatelessWidget {
  const HeroArt({
    super.key,
    required this.backdropUrl,
    required this.posterUrl,
    required this.seed,
    this.backdrops = const [],
    this.providerOf,
  });

  final String? backdropUrl;
  final String? posterUrl;
  final String seed;

  /// More backdrops of the title with their sizes, when known.
  final List<ArtCandidate> backdrops;

  /// The image of a URL; tests pass memory images.
  final ImageProvider Function(String url, int? width)? providerOf;

  @override
  Widget build(BuildContext context) {
    String? usable(String? u) => u == null || u.isEmpty ? null : u;
    final poster = usable(posterUrl);
    final main = usable(backdropUrl);
    return LayoutBuilder(
      builder: (context, c) {
        final aspect = c.maxHeight > 0 && c.maxHeight.isFinite
            ? c.maxWidth / c.maxHeight
            : 16 / 9;
        final candidates = [if (main != null) ArtCandidate(main), ...backdrops];
        final backdrop = pickBackdrop(candidates, aspect);
        double aspectOf(String url) => candidates
            .firstWhere((c) => c.url == url, orElse: () => ArtCandidate(url))
            .aspect;
        final url = backdrop ?? poster;
        // Demo art and no art at all: as before.
        if (url == null || url.startsWith(kDemoArtScheme)) {
          return Artwork(url: url, seed: seed, style: ArtStyle.backdrop);
        }
        // Decoded as wide as the picture will stand: a poster on a wide hero
        // is far narrower than the hero, a backdrop on the tall hero of a
        // phone far wider (its sides are cut, the rest must stay sharp). A
        // backdrop of unknown size may be as wide as 2.4:1.
        final box = c.biggest;
        final shown = box.width.isFinite && box.height.isFinite
            ? backdrop == null
                  ? heroArtRect(box, 2 / 3, maxZoom: kHeroNarrowMaxZoom).width
                  : math.max(
                      heroArtRect(box, aspectOf(backdrop)).width,
                      math.min(
                        box.width,
                        heroArtRect(
                          box,
                          math.max(aspectOf(backdrop), 2.4),
                        ).width,
                      ),
                    )
            : c.maxWidth;
        final width = decodeWidth(context, shown);
        // In full size on a big screen (BUG-260).
        final art = screenArtworkProvider(context, url, width: width);
        final provider = providerOf?.call(url, width) ?? art.first;
        // The edges are measured on the same file, decoded small.
        final source =
            providerOf?.call(url, null) ??
            screenArtworkSource(context, url, width: width).first;
        return _WideArt(
          key: ValueKey(url),
          url: url,
          provider: provider,
          sharp: providerOf == null ? art.sharp : null,
          source: source,
          // A poster alone is narrow for sure; a backdrop is measured.
          guess: backdrop == null ? 2 / 3 : null,
          seed: seed,
        );
      },
    );
  }
}

class _WideArt extends StatefulWidget {
  const _WideArt({
    super.key,
    required this.url,
    required this.provider,
    required this.sharp,
    required this.source,
    required this.guess,
    required this.seed,
  });

  final String url;
  final ImageProvider provider;
  final ImageProvider? sharp;
  final ImageProvider source;

  /// The shape until the picture is decoded; null: unknown.
  final double? guess;
  final String seed;

  @override
  State<_WideArt> createState() => _WideArtState();
}

class _WideArtState extends State<_WideArt> {
  ImageStream? _stream;
  late final _listener = ImageStreamListener(_onImage, onError: _onError);
  double? _aspect;
  bool _failed = false;
  ArtEdges? _edges;
  bool _measuring = false;

  /// BUG-807: asked for again while it is on screen, as the posters are.
  Timer? _retry;
  int _failures = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(_WideArt old) {
    super.didUpdateWidget(old);
    if (old.provider != widget.provider) {
      _failed = false;
      _retry?.cancel();
      _retry = null;
      _failures = 0;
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
    _failures = 0;
    if (!mounted || h == 0) return;
    final aspect = w / h;
    if (aspect == _aspect && !_failed) return;
    setState(() {
      _aspect = aspect;
      _failed = false;
    });
  }

  void _onError(Object _, StackTrace? _) {
    if (!mounted) return;
    setState(() => _failed = true);
    if (_retry != null || !artworkMayReturn(widget.url)) return;
    unawaited(widget.provider.evict());
    _retry = Timer(artworkRetryPause(_failures++), () {
      _retry = null;
      _stream?.removeListener(_listener);
      _stream = null;
      // What stands in for the picture stays until it is here.
      _resolve();
    });
  }

  /// The edge colours, from the cache or measured once (in an isolate).
  ArtEdges? _edgesFor() {
    final known = _edges ?? ArtEdgesCache.peek(widget.url);
    if (known != null || _measuring) return known;
    _measuring = true;
    ArtEdgesCache.load(widget.url, widget.source).then((e) {
      // A failed measure is tried again at the next build.
      _measuring = false;
      if (mounted && e != null) setState(() => _edges = e);
    });
    return null;
  }

  @override
  void dispose() {
    _retry?.cancel();
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Artwork(url: null, seed: widget.seed, style: ArtStyle.backdrop);
    }
    Widget image() =>
        SharpenedImage(first: widget.provider, sharp: widget.sharp);
    final aspect = _aspect ?? widget.guess;
    // Measuring a backdrop: it covers the hero, as it most likely will.
    if (aspect == null) return SizedBox.expand(child: image());
    return LayoutBuilder(
      builder: (context, c) {
        final box = c.biggest;
        final rect = heroArtRect(
          box,
          aspect,
          maxZoom: aspect >= kHeroWideAspect
              ? kHeroMaxZoom
              : kHeroNarrowMaxZoom,
        );
        final feather = heroFeather(rect, box);
        final start = feather.start > 0;
        final end = feather.end > 0;
        final picture = Positioned.fromRect(
          rect: rect,
          child: start || end
              ? _Feathered(
                  start: feather.start / rect.width,
                  end: feather.end / rect.width,
                  child: image(),
                )
              : image(),
        );
        if (!start && !end) {
          return ClipRect(
            child: Stack(fit: StackFit.expand, children: [picture]),
          );
        }
        final edges = _edgesFor();
        final motion = PaMotion.of(context);
        return ClipRect(
          key: const ValueKey('hero-art-extended'),
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedOpacity(
                opacity: edges == null ? 0 : 1,
                duration: motion.reduceMotion
                    ? Duration.zero
                    : motion.crossfadeArt.duration,
                child: edges == null
                    ? const SizedBox.expand()
                    : CustomPaint(
                        painter: HeroExtensionPainter(
                          edges: edges,
                          picture: rect,
                          featherStart: feather.start,
                          featherEnd: feather.end,
                          page: KColors.bgBase,
                        ),
                      ),
              ),
              picture,
            ],
          ),
        );
      },
    );
  }
}

/// [child] with its start and end sides fading out over [start] and
/// [end] of its width (0: no fade).
class _Feathered extends StatelessWidget {
  const _Feathered({
    required this.start,
    required this.end,
    required this.child,
  });

  final double start;
  final double end;
  final Widget child;

  @override
  Widget build(BuildContext context) => ShaderMask(
    key: const ValueKey('hero-art-picture'),
    blendMode: BlendMode.dstIn,
    shaderCallback: (r) {
      final opaque = KColors.onArt;
      // Eased (smoothstep), so neither end of the fade shows a line.
      const ease = [0.0, .1, .35, .65, .9, 1.0];
      const at = [0.0, .2, .4, .6, .8, 1.0];
      final colours = <Color>[], stops = <double>[];
      for (var i = 0; i < ease.length; i++) {
        colours.add(start > 0 ? opaque.withValues(alpha: ease[i]) : opaque);
        stops.add(start * at[i]);
      }
      for (var i = ease.length - 1; i >= 0; i--) {
        colours.add(end > 0 ? opaque.withValues(alpha: ease[i]) : opaque);
        stops.add(1 - end * at[i]);
      }
      return LinearGradient(colors: colours, stops: stops).createShader(r);
    },
    child: child,
  );
}

/// The extension of a picture standing in [picture] (DSN-040): its edge
/// colours row by row, carried out to the hero's sides and sinking into
/// the picture's ambient colour and the [page] colour towards the far
/// edges. Drawn as a colour mesh (smooth, no blur pass).
class HeroExtensionPainter extends CustomPainter {
  HeroExtensionPainter({
    required this.edges,
    required this.picture,
    required this.page,
    this.featherStart = 0,
    this.featherEnd = 0,
  });

  final ArtEdges edges;
  final Rect picture;
  final Color page;

  /// How far the picture's start and end sides fade (see [heroFeather]).
  final double featherStart;
  final double featherEnd;

  /// How far (a share of the picture's rows) the rows blend into each
  /// other at the hero's side.
  static const reach = .5;

  @override
  void paint(Canvas canvas, Size size) {
    final ambient = Color.lerp(edges.ambient, page, .35)!;
    canvas.drawRect(Offset.zero & size, Paint()..color = ambient);
    // Under the fading side of the picture the edge colour is full, so
    // the picture dissolves into its own colour.
    if (picture.left > 0) {
      _side(
        canvas,
        size,
        edges.start,
        ambient,
        inner: picture.left + featherStart,
        edge: picture.left,
        outer: 0,
      );
    }
    if (picture.right < size.width) {
      _side(
        canvas,
        size,
        edges.end,
        ambient,
        inner: picture.right - featherEnd,
        edge: picture.right,
        outer: size.width,
      );
    }
  }

  void _side(
    Canvas canvas,
    Size size,
    List<Color> rows,
    Color ambient, {
    required double inner,
    required double edge,
    required double outer,
  }) {
    final n = rows.length;
    if (n == 0) return;
    // From the picture's side outwards: the edge colours row by row,
    // turning smoothly (rows blending into each other more and more) into
    // the ambient colour and the page.
    const steps = [0.0, .12, .28, .5, .75, 1.0];
    final xs = [inner, for (final t in steps) edge + (outer - edge) * t];
    final mean = _mean(rows);
    // A narrow gap (a 21:9 window's end side) only begins the change: the
    // colours change over at least one and a half heights of the hero.
    final span = (outer - edge).abs();
    final scale = span / math.max(span, size.height * 1.5);
    final smoothed = [
      for (final t in [0.0, ...steps])
        _blur(rows, (t * scale * reach * n).round().clamp(0, n)),
    ];
    Color at(int rowIndex, int column) {
      final t = (column == 0 ? 0.0 : steps[column - 1]) * scale;
      final eased = Curves.easeInOut.transform(t);
      final c = Color.lerp(smoothed[column][rowIndex], mean, eased * .6)!;
      return Color.lerp(
        Color.lerp(c, ambient, eased)!,
        page,
        .08 + .22 * eased,
      )!;
    }

    final positions = <Offset>[];
    final colours = <Color>[];
    final indices = <int>[];
    // One more row on each end, so the mesh reaches the hero's top and
    // bottom however the picture stands.
    final ys = <double>[
      math.min(0, picture.top),
      for (var i = 0; i < n; i++) picture.top + picture.height * (i + .5) / n,
      math.max(size.height, picture.bottom),
    ];
    for (var j = 0; j < ys.length; j++) {
      for (var k = 0; k < xs.length; k++) {
        positions.add(Offset(xs[k], ys[j]));
        colours.add(at((j - 1).clamp(0, n - 1), k));
      }
    }
    final cols = xs.length;
    for (var j = 0; j + 1 < ys.length; j++) {
      for (var k = 0; k + 1 < cols; k++) {
        final a = j * cols + k, b = a + 1, c = a + cols, d = c + 1;
        indices.addAll([a, b, c, b, d, c]);
      }
    }
    canvas.drawVertices(
      ui.Vertices(
        VertexMode.triangles,
        positions,
        colors: colours,
        indices: indices,
      ),
      BlendMode.dst,
      Paint(),
    );
  }

  static Color _mean(List<Color> c) {
    var r = 0.0, g = 0.0, b = 0.0;
    for (final x in c) {
      r += x.r;
      g += x.g;
      b += x.b;
    }
    final n = math.max(c.length, 1);
    return Color.from(alpha: 1, red: r / n, green: g / n, blue: b / n);
  }

  /// [c] with each row averaged with its neighbours within [radius].
  static List<Color> _blur(List<Color> c, int radius) => radius == 0
      ? c
      : [
          for (var i = 0; i < c.length; i++)
            _mean(
              c.sublist(
                math.max(0, i - radius),
                math.min(c.length, i + radius + 1),
              ),
            ),
        ];

  @override
  bool shouldRepaint(HeroExtensionPainter old) =>
      old.edges != edges ||
      old.picture != picture ||
      old.page != page ||
      old.featherStart != featherStart ||
      old.featherEnd != featherEnd;
}

/// Fades the lower part of a hero picture, from the share [from] of its
/// height down to nothing at the bottom, so it ends in the page.
///
/// BUG-141: the hero is a share of the window, so its height is rarely whole
/// pixels. The mask covers the last, partly filled row of pixels only in
/// part, and the picture showed through there as a bright line. The picture
/// is therefore cut one pixel above the end of the mask, where it is
/// invisible anyway.
class HeroFadeOut extends StatelessWidget {
  const HeroFadeOut({super.key, required this.from, required this.child});

  final double from;
  final Widget child;

  @override
  Widget build(BuildContext context) => HeroStretch(
    child: ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (r) => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        // Eased (smoothstep): a straight ramp shows a line where it begins.
        colors: [
          KColors.onArt,
          for (final a in const [1.0, .95, .82, .6, .35, .14, .03, 0.0])
            KColors.onArt.withValues(alpha: a),
        ],
        stops: [
          0,
          for (final t in const [0.0, .14, .28, .43, .58, .73, .88, 1.0])
            from + (1 - from) * t,
        ],
      ).createShader(r),
      child: ClipRect(
        clipper: const _AboveLastRow(),
        clipBehavior: Clip.hardEdge,
        child: child,
      ),
    ),
  );
}

class _AboveLastRow extends CustomClipper<Rect> {
  const _AboveLastRow();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width, size.height > 1 ? size.height - 1 : 0);

  @override
  bool shouldReclip(_AboveLastRow oldClipper) => false;
}
