// SPDX-License-Identifier: MPL-2.0
//
// Artwork: network/file images with a deterministic placeholder drawn in code
// (no bundled third-party art). Placeholders are seeded by a string, so a
// title always gets the same colours and shapes.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'artwork_image.dart';
import 'logo.dart';
import '../theme/kinolune_theme.dart';

enum ArtStyle { poster, backdrop, album }

/// `posterUrl`/`backdropUrl` prefix used by the demo library.
const kDemoArtScheme = 'demo:';

/// Asset of the brand placeholder of [style].
String placeholderAsset(ArtStyle style) => switch (style) {
  ArtStyle.poster => 'assets/placeholders/poster.png',
  ArtStyle.backdrop => 'assets/placeholders/backdrop.png',
  ArtStyle.album => 'assets/placeholders/album.png',
};

/// Brand placeholder for missing art (design/placeholders, DSN-006) with the
/// title on top for posters.
class BrandPlaceholder extends StatelessWidget {
  const BrandPlaceholder({
    super.key,
    required this.style,
    this.title,
    this.subtitle,
  });

  final ArtStyle style;
  final String? title;
  final String? subtitle;

  /// Whether the title is drawn: a small picture stands in a row beside it.
  bool _named(double w) => title != null && w >= 60;

  /// Music has its note, everything else the mark, both of one weight.
  Widget _sign(double size) => style == ArtStyle.album
      ? Icon(Icons.music_note_rounded, size: size, color: KColors.overlay(.16))
      : FlatMark(size: size, color: KColors.overlay(.14));

  @override
  Widget build(BuildContext context) {
    // Artwork is decorative: the card or page names the title (QA-009:
    // screen readers announced an unnamed "image" under every card).
    // DSN-044: drawn from the palette in use, so it changes with it.
    final image = DecoratedBox(
      key: const ValueKey('art-placeholder'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [KColors.bgElevated2, KColors.bgElevated],
        ),
      ),
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, c) => Align(
            alignment: style == ArtStyle.poster && _named(c.maxWidth)
                ? const Alignment(0, -.35)
                : Alignment.center,
            // A hero has words over it: nothing to draw behind them. On a
            // phone it is the wide art that stands upright.
            child:
                c.maxWidth > 420 ||
                    style == ArtStyle.backdrop && c.maxHeight > c.maxWidth
                ? const SizedBox.shrink()
                : _sign((c.biggest.shortestSide * .3).clamp(12.0, 96.0)),
          ),
        ),
      ),
    );
    final t = title;
    if (t == null || style != ArtStyle.poster) return image;
    return Stack(
      fit: StackFit.expand,
      children: [
        image,
        // The title drawn on the art is decoration too (QA-009).
        ExcludeSemantics(
          child: LayoutBuilder(
            builder: (context, c) => !_named(c.maxWidth)
                ? const SizedBox.shrink()
                : Padding(
                    // The bar of a started film lies along the bottom edge
                    // ([PosterWatchMarks]); the words stand above it.
                    padding: EdgeInsets.all(c.maxWidth * .08)
                        .copyWith(bottom: math.max(c.maxWidth * .08, 16)),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t,
                          // Drawn on the art, in its size (BUG-218).
                          textScaler: TextScaler.noScaling,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: KColors.onArt.withValues(alpha: .9),
                            // No word of it is broken while it can be read.
                            fontSize: math.min(
                              _wholeWords(t, c.maxWidth),
                              (c.maxWidth * .1).clamp(8.0, 28.0),
                            ),
                            fontWeight: FontWeight.w600,
                            height: 1.15,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            textScaler: TextScaler.noScaling,
                            style: TextStyle(
                              color: KColors.onArt.withValues(alpha: .6),
                              fontSize: (c.maxWidth * .07).clamp(6.0, 18.0),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

/// An iPhone gives the app's folder another name with every update: a path
/// inside it counts from there, or the drawn covers would change (BUG-444).
final _appFolder = RegExp(
  r'^.*/Containers/(?:Data|Shared)/(?:Application|AppGroup)/[0-9A-Fa-f-]{36}/',
);

int _hash(String s) {
  if (s.contains('/Containers/')) s = s.replaceFirst(_appFolder, '');
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

/// Shows [url] (http(s) or local file) and falls back to [GeneratedArt].
class Artwork extends StatelessWidget {
  const Artwork({
    super.key,
    required this.url,
    required this.seed,
    required this.style,
    this.title,
    this.subtitle,
    this.wholeScreen = false,
  });

  final String? url;
  final String seed;

  /// A picture as large as the page: in full size on a big screen
  /// ([screenArtworkProvider]).
  final bool wholeScreen;
  final ArtStyle style;
  final String? title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final u = url;
    // Demo library: art drawn in code, seeded by the item.
    if (u != null && u.startsWith(kDemoArtScheme)) {
      return GeneratedArt(
        seed: seed,
        style: style,
        title: title,
        subtitle: subtitle,
      );
    }
    final Widget fallback = style == ArtStyle.album
        ? GeneratedArt(
            seed: seed,
            style: style,
            title: title,
            subtitle: subtitle,
          )
        : BrandPlaceholder(style: style, title: title, subtitle: subtitle);
    if (u == null || u.isEmpty) return fallback;
    return _ArtPicture(url: u, wholeScreen: wholeScreen, fallback: fallback);
  }
}

/// Whether a picture that failed may come back with the network: a file or an
/// asset does not.
bool artworkMayReturn(String url) =>
    url.startsWith('http://') || url.startsWith('https://');

/// How long to wait after so many [failures] in a row; the last pause repeats.
Duration artworkRetryPause(int failures) =>
    Duration(seconds: const [3, 10, 30, 60][math.min(failures, 3)]);

/// The picture of an [Artwork]. BUG-807: one from the network that failed is
/// asked for again while it is on screen, else the placeholder would stay
/// after the network returns.
class _ArtPicture extends StatefulWidget {
  const _ArtPicture({
    required this.url,
    required this.wholeScreen,
    required this.fallback,
  });

  final String url;
  final bool wholeScreen;
  final Widget fallback;

  @override
  State<_ArtPicture> createState() => _ArtPictureState();
}

class _ArtPictureState extends State<_ArtPicture> {
  Timer? _retry;

  /// Failures in a row.
  int _failures = 0;

  /// Part of the key: an [Image] does not ask again for an equal picture.
  int _attempt = 0;

  /// The failure already counted.
  Object? _lastError;

  @override
  void didUpdateWidget(_ArtPicture old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _reset();
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  void _reset() {
    _retry?.cancel();
    _retry = null;
    _failures = 0;
  }

  void _failed(ImageProvider image, Object error) {
    // A rebuild shows the same failure again.
    if (identical(error, _lastError)) return;
    _lastError = error;
    if (!artworkMayReturn(widget.url)) return;
    // Not every provider forgets its failure by itself.
    unawaited(image.evict());
    if (_retry != null) return;
    _retry = Timer(artworkRetryPause(_failures++), () {
      _retry = null;
      setState(() => _attempt++);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Remote art comes from the core's disk cache in the size on screen and
    // is decoded at that size off the UI thread (LIB-013).
    return LayoutBuilder(
      builder: (context, c) {
        final width = decodeWidth(context, c.maxWidth);
        final art = widget.wholeScreen
            ? screenArtworkProvider(context, widget.url, width: width)
            : (first: artworkProvider(widget.url, width: width), sharp: null);
        Widget error(BuildContext _, Object error, StackTrace? _) {
          _failed(art.first, error);
          return widget.fallback;
        }

        Widget frame(BuildContext _, Widget child, int? frame, bool _) {
          if (frame != null) {
            _reset();
            return child;
          }
          // The placeholder stays while a new try loads.
          return _failures > 0 ? widget.fallback : child;
        }

        final key = ValueKey(_attempt);
        if (widget.wholeScreen) {
          return SharpenedImage(
            key: key,
            first: art.first,
            sharp: art.sharp,
            errorBuilder: error,
            frameBuilder: frame,
          );
        }
        return Image(
          key: key,
          image: art.first,
          excludeFromSemantics: true,
          fit: BoxFit.cover,
          errorBuilder: error,
          frameBuilder: frame,
          gaplessPlayback: true,
        );
      },
    );
  }
}

/// The main colour of the [GeneratedArt] of [seed] (DSN-030: a Detail page
/// tints its ambient light with it, as with the colour of a real poster).
Color generatedArtColour(String seed) =>
    HSLColor.fromAHSL(1, (_hash(seed) % 360).toDouble(), .42, .33).toColor();

/// Paints the [GeneratedArt] of [seed] (without its title) on [canvas]: the
/// demo library's cards in the TV launcher (PLAY-AND-009).
void paintGeneratedArt(Canvas canvas, Size size, String seed, ArtStyle style) =>
    _ArtPainter(_hash(seed), style).paint(canvas, size);

class GeneratedArt extends StatelessWidget {
  const GeneratedArt({
    super.key,
    required this.seed,
    required this.style,
    this.title,
    this.subtitle,
  });

  final String seed;
  final ArtStyle style;
  final String? title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final painter = _ArtPainter(_hash(seed), style);
    final t = title;
    if (t == null) {
      return CustomPaint(painter: painter, child: const SizedBox.expand());
    }
    return CustomPaint(
      painter: painter,
      // The title drawn on the art is decoration (QA-009).
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, c) {
            final w = c.maxWidth;
            return Padding(
              // On a poster clear of the bar that says how far it was watched.
              padding: EdgeInsets.fromLTRB(
                w * .08,
                w * .08,
                w * .08,
                w * (style == ArtStyle.poster ? .17 : .08),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _breakable(t.toUpperCase()),
                    // Drawn on the art, in its size (BUG-218).
                    textScaler: TextScaler.noScaling,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: KColors.onArt,
                      fontSize: _wholeWords(t, w),
                      fontWeight: FontWeight.w800,
                      height: 1.05,
                      letterSpacing: w * .006,
                      shadows: const [
                        Shadow(color: Color(0x88000000), blurRadius: 8),
                      ],
                    ),
                  ),
                  if (subtitle != null) ...[
                    SizedBox(height: w * .025),
                    Text(
                      subtitle!,
                      textScaler: TextScaler.noScaling,
                      maxLines: 1,
                      style: TextStyle(
                        color: KColors.onArt.withValues(alpha: .75),
                        fontSize: (w * .065).clamp(6.0, 18.0),
                        fontWeight: FontWeight.w500,
                        letterSpacing: w * .01,
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// [title] with a place to break after the dots and underscores of a file
/// name.
String _breakable(String title) =>
    title.replaceAllMapped(RegExp(r'[._](?=\S)'), (m) => '${m[0]}\u200b');

/// Where a line may end: spaces, the joints of a file name, and any
/// character of a script written without spaces.
final _joints = RegExp(
  r'[\s._\-]+|[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}'
  r'\p{Script=Hangul}\p{Script=Thai}ー]',
  unicode: true,
);

/// The size of the title of a drawn poster [w] wide: no word of it is
/// broken, unless that would make it too small to read.
double _wholeWords(String title, double w) {
  final size = (w * .115).clamp(8.0, 40.0);
  final longest = title.split(_joints).fold(1, (n, x) => math.max(n, x.length));
  // A capital of this weight with its spacing is about .8 of its size wide.
  return (w * .84 / longest / .8).clamp(math.max(8.0, size * .5), size);
}

class _ArtPainter extends CustomPainter {
  _ArtPainter(this.h, this.style);

  final int h;
  final ArtStyle style;

  double _r(int i) => ((h >> (i % 24)) ^ (h * (i + 7))) % 1000 / 1000.0;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final hue = (h % 360).toDouble();
    final hue2 = (hue + 25 + _r(1) * 70) % 360;
    // Quieter than a real picture (DSN-053): many of them fill a page.
    final c1 = HSLColor.fromAHSL(1, hue, .42, .33).toColor();
    final c2 = HSLColor.fromAHSL(1, hue2, .46, .1).toColor();
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [c1, c2],
        ).createShader(rect),
    );
    switch (style) {
      case ArtStyle.album:
        _album(canvas, size, hue);
      case ArtStyle.poster:
      case ArtStyle.backdrop:
        _scene(canvas, size, hue, hue2);
    }
  }

  void _scene(Canvas canvas, Size s, double hue, double hue2) {
    final w = s.width, hgt = s.height;
    // Moon / sun with halo.
    final orb = Offset(
      w * (.2 + _r(2) * .6),
      hgt * (style == ArtStyle.poster ? .18 + _r(3) * .2 : .2 + _r(3) * .25),
    );
    final rad = math.min(w, hgt) * (.1 + _r(4) * .1);
    final orbColor = HSLColor.fromAHSL(1, (hue + 180) % 360, .5, .82).toColor();
    canvas.drawCircle(
      orb,
      rad * 2.6,
      Paint()
        ..shader = RadialGradient(
          colors: [
            orbColor.withValues(alpha: .35),
            orbColor.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: orb, radius: rad * 2.6)),
    );
    Path disc(Offset c, double r) =>
        Path()..addOval(Rect.fromCircle(center: c, radius: r));
    var moon = disc(orb, rad);
    if (_r(5) > .45) {
      // A crescent is cut out, so its halo shows where the disc is dark.
      moon = Path.combine(
        PathOperation.difference,
        moon,
        disc(orb + Offset(rad * .45, -rad * .2), rad * .9),
      );
    }
    canvas.drawPath(moon, Paint()..color = orbColor);
    // Layered hills.
    for (var layer = 0; layer < 3; layer++) {
      final base = hgt * (.55 + layer * .13);
      final amp = hgt * (.06 + _r(10 + layer) * .08);
      final freq = 1.2 + _r(20 + layer) * 2.2;
      final phase = _r(30 + layer) * math.pi * 2;
      final path = Path()..moveTo(0, hgt);
      // Counted, not added up: the last point is the edge itself.
      for (var i = 0; i <= 48; i++) {
        final x = w * i / 48;
        final y =
            base -
            amp * math.sin(x / w * math.pi * freq + phase) -
            amp * .4 * math.sin(x / w * math.pi * freq * 2.7 + phase * 1.3);
        path.lineTo(x, y);
      }
      path
        ..lineTo(w, hgt)
        ..close();
      final light = .2 - layer * .06;
      canvas.drawPath(
        path,
        Paint()
          ..color = HSLColor.fromAHSL(
            1,
            (hue2 + layer * 8) % 360,
            .36,
            light.clamp(.03, 1),
          ).toColor(),
      );
    }
    // Vignette for legibility.
    canvas.drawRect(
      Offset.zero & s,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Color(0x00000000), Color(0x99000000)],
          stops: [0, .55, 1],
        ).createShader(Offset.zero & s),
    );
  }

  /// A cover without a picture (DSN-054): one soft shape of light in two
  /// related tones, so a shelf of them stays calm and each is still told
  /// from its neighbours by its hue, its shape and where it stands.
  void _album(Canvas canvas, Size s, double hue) {
    final m = math.min(s.width, s.height);
    final near = (hue + (_r(4) > .5 ? 26 : -26)) % 360;
    final box = Offset.zero & s;
    final deep = HSLColor.fromAHSL(1, hue, .46, .13).toColor();
    final light = HSLColor.fromAHSL(1, near, .5, .52).toColor();
    final mid = HSLColor.fromAHSL(1, hue, .44, .3).toColor();
    canvas
      ..save()
      ..clipRect(box)
      ..drawRect(
        box,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [mid, deep],
          ).createShader(box),
      );
    switch (h % 3) {
      case 0: // a lit disc behind a dark one: the edge of a moon
        final c = Offset(s.width * (.4 + _r(2) * .2), s.height * .5);
        final r = m * (.3 + _r(3) * .06);
        final turn = _r(5) * math.pi * 2;
        final off = Offset(math.cos(turn), math.sin(turn)) * m * .1;
        final glow = Rect.fromCircle(center: c, radius: r * 1.9);
        canvas
          ..drawOval(
            glow,
            Paint()
              ..shader = RadialGradient(
                colors: [
                  light.withValues(alpha: .5),
                  light.withValues(alpha: 0),
                ],
              ).createShader(glow),
          )
          ..drawCircle(c, r, Paint()..color = light)
          ..drawCircle(
            c + off,
            r * 1.02,
            Paint()
              ..shader =
                  LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color.lerp(mid, deep, .55)!, deep],
                  ).createShader(
                    Rect.fromCircle(center: c + off, radius: r * 1.02),
                  ),
          );
      case 1: // folds of cloth lit from one side
        const folds = 5;
        canvas
          ..translate(s.width / 2, s.height / 2)
          ..rotate((_r(2) - .5) * .7)
          ..translate(-m, -m);
        final w = 2 * m / folds;
        for (var i = 0; i < folds; i++) {
          final fold = Rect.fromLTWH(i * w, 0, w + .5, 2 * m);
          canvas.drawRect(
            fold,
            Paint()
              ..shader = LinearGradient(
                colors: [Color.lerp(mid, light, .25 + .5 * _r(6 + i))!, deep],
                stops: const [0, .92],
              ).createShader(fold),
          );
        }
      default: // a low sun behind two hills
        final sun = Offset(s.width * (.3 + _r(2) * .4), s.height * .52);
        final glow = Rect.fromCircle(center: sun, radius: m * .72);
        canvas.drawRect(
          box,
          Paint()
            ..shader = RadialGradient(
              colors: [
                light,
                light.withValues(alpha: .45),
                light.withValues(alpha: 0),
              ],
              stops: const [0, .3, 1],
            ).createShader(glow),
        );
        for (var i = 0; i < 2; i++) {
          final y = s.height * (.6 + i * .17);
          final lift = s.height * (.1 + _r(8 + i) * .08);
          final side = (_r(10) > .5) == (i == 0);
          canvas.drawPath(
            Path()
              ..moveTo(0, s.height)
              ..lineTo(0, y + (side ? lift : 0))
              ..cubicTo(
                s.width * .35,
                y - lift * (side ? .2 : 1),
                s.width * .65,
                y - lift * (side ? 1 : .2),
                s.width,
                y + (side ? 0 : lift),
              )
              ..lineTo(s.width, s.height)
              ..close(),
            Paint()..color = Color.lerp(mid, deep, .45 + i * .55)!,
          );
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ArtPainter old) => old.h != h || old.style != style;
}
