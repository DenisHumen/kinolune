// SPDX-License-Identifier: MPL-2.0
//
// Empty-state illustrations (DSN-016, logo v2 glass crescent) in the app
// (DSN-021). assets/empty-states/{dark,light}/*.svg are copies of
// design/brand/export/empty-states (`npm run brand:apply` in design/).

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

/// Which illustration an [EmptyArtImage] draws: one per kind of «nothing
/// here yet». The names are the file names of the export.
enum EmptyArt {
  /// The library has no films or shows yet.
  library,

  /// No sources are connected.
  sources,

  /// Nothing found, or nothing searched yet.
  search,

  /// The watchlist («Буду смотреть», «Просто посмотреть») is empty.
  watchlist,

  /// No connection, or nothing saved for offline.
  offline,

  /// No music.
  music;

  /// The asset for a UI of [brightness]: the light set on light themes.
  String asset(Brightness brightness) =>
      'assets/empty-states/${brightness == Brightness.light ? 'light' : 'dark'}/$name.svg';
}

/// The illustration [art] in the scheme of the current theme, [height] tall
/// (the drawings are 4:3).
///
/// Decorative: the title and the hint of the empty state say everything, so
/// screen readers skip it. It fades in and rises a little on
/// `motion.page` (DSN-013/DSN-025); under Reduce Motion it is shown at once.
class EmptyArtImage extends StatelessWidget {
  const EmptyArtImage(this.art, {super.key, this.height = 150});

  /// Aspect ratio of the drawings (512×384).
  static const aspect = 4 / 3;

  /// How far the picture rises while it fades in, in logical pixels.
  static const rise = 8.0;

  final EmptyArt art;
  final double height;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final t = PaMotion.of(context).page;
    final picture = SvgPicture.asset(
      art.asset(brightness),
      key: ValueKey('empty-art-${art.name}'),
      width: height * aspect,
      height: height,
      excludeFromSemantics: true,
      // The size is fixed, so the layout does not jump when the file loads.
      placeholderBuilder: (_) =>
          SizedBox(width: height * aspect, height: height),
    );
    return ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: t.duration,
        curve: t.curve,
        builder: (context, v, child) => Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, (1 - v) * rise),
            child: child,
          ),
        ),
        child: picture,
      ),
    );
  }
}
