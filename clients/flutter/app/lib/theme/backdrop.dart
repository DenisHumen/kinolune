// SPDX-License-Identifier: MPL-2.0
//
// The background of every page (DSN-030, DSN-053): the palette colour lit by
// the art on the screen. The light has one source, the picture at the top of
// the page (KRoomSource), and falls off the way it does on a wall and a
// floor: no spots of its own, nothing that drifts behind the text, never
// brighter than small text allows (PaRoomField.maxLuminance). The page
// transition (KPageTransitionsBuilder) puts one under every page route, so
// scaffolds are transparent and nothing has to remember to draw it.
//
// Off (PaAmbientMode.off: «Reduce transparency», high contrast) the
// background is the even palette colour.
//
// Each page is also one card group (PaCardGroupScope, DSN-026): while a
// card shows its preview, the other cards of the page grey out.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'kinolune_theme.dart';
import 'room.dart';

/// The palette background, lit by the art of the page.
class KBackdrop extends StatefulWidget {
  const KBackdrop({super.key, required this.child});

  final Widget child;

  @override
  State<KBackdrop> createState() => _KBackdropState();
}

class _KBackdropState extends State<KBackdrop> {
  final _group = PaCardGroup();

  @override
  void dispose() {
    _group.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => KRoomBackdrop(
    base: KColors.bgBase,
    child: PaCardGroupScope(group: _group, child: widget.child),
  );
}
