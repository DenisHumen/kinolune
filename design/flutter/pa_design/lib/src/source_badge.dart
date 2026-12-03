// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/widgets.dart';

import 'icon_view.dart';
import 'sources.g.dart';
import 'tokens.g.dart';

/// The icon of a source or service on a small glass tile (DSN-007): the
/// thin glass of the scheme (tint, a highlight edge and a soft top sheen, no
/// blur, so it is cheap in long lists and on TV boxes) with the neutral glyph
/// on top. Kinolune's own server gets the accent crescent. Colours come only
/// from [scheme], so a new palette (docs/design/palette-v2.md) restyles it.
class PaSourceBadge extends StatelessWidget {
  const PaSourceBadge(
    this.source, {
    super.key,
    this.size = 40,
    this.scheme = PaColorScheme.dark,
    this.semanticLabel,
  });

  final PaSourceIcon source;

  /// Edge of the tile; the glyph takes 55 % of it.
  final double size;
  final PaColorScheme scheme;
  final String? semanticLabel;

  /// Colour of the glyph: the accent for Kinolune, the icon colour otherwise.
  static Color glyphColor(PaSourceIcon source, PaColorScheme scheme) =>
      source.kind == PaSourceKind.own ? scheme.textLink : scheme.iconPrimary;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.28);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: radius,
        color: scheme.glassThinTint,
        border: Border.all(color: scheme.glassThinHighlight),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [scheme.glassThinHighlight, scheme.glassThinTint],
        ),
      ),
      child: PaIconView(
        source.icon,
        size: size * 0.55,
        color: glyphColor(source, scheme),
        semanticLabel: semanticLabel,
      ),
    );
  }
}
