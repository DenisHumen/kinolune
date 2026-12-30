// SPDX-License-Identifier: MPL-2.0
//
// «Поднять картинку» (DSN-067, docs/design/tv-mode.md 3.1): a face may stand
// where the words and the cards are, and nothing here knows a face. The
// person moves the large picture of a title up, a step at a time; it stands
// the same on Home and on the page of the title, or it would jump between
// them.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../l10n/l10n.dart';
import '../../screens/detail_actions.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart' show KDensity;
import '../../widgets/hero_art.dart' show HeroFadeOut;

/// How far the steps go, shares of the screen's height. Further than the last
/// one the dark over the lower part no longer hides where the picture ends.
const tvRaiseSteps = [0.0, .08, .15, .22];

/// The large picture of the title [id], as high as it was raised.
class TvRaised extends StatelessWidget {
  const TvRaised({super.key, required this.id, required this.child});

  final String id;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!KDensity.of(context).isTv) return child;
    final height = MediaQuery.sizeOf(context).height;
    final motion = PaMotion.of(context);
    return ValueListenableBuilder<Map<String, int>>(
      valueListenable: Services.of(context).tvMode.raised,
      child: child,
      builder: (context, raised, child) => TweenAnimationBuilder<double>(
        tween: Tween(end: tvRaiseSteps[raised[id] ?? 0]),
        duration: motion.reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        child: child,
        // The same widgets at any height: the picture is not loaded again.
        builder: (context, up, child) => Transform.translate(
          offset: Offset(0, -up * height),
          child: _Melting(on: up > 0, child: child!),
        ),
      ),
    );
  }
}

/// The lower end of the picture goes out softly once it is off the edge.
class _Melting extends StatefulWidget {
  const _Melting({required this.on, required this.child});

  final bool on;
  final Widget child;

  @override
  State<_Melting> createState() => _MeltingState();
}

class _MeltingState extends State<_Melting> {
  final _picture = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final picture = KeyedSubtree(key: _picture, child: widget.child);
    return widget.on ? HeroFadeOut(from: .72, child: picture) : picture;
  }
}

/// The entries of «…» for the title [id]; none away from a TV or without a
/// picture to move.
List<DetailMenuEntry> tvRaiseEntries(
  BuildContext context,
  String id, {
  required String? backdropUrl,
}) {
  if (!KDensity.of(context).isTv || (backdropUrl ?? '').isEmpty) {
    return const [];
  }
  final l = context.l10n;
  final mode = Services.read(context).tvMode;
  final step = mode.raised.value[id] ?? 0;
  return [
    if (step < tvRaiseSteps.length - 1)
      DetailMenuEntry(
        key: const ValueKey('detail-raise-picture'),
        icon: Icons.vertical_align_top_rounded,
        label: l.tvRaisePicture,
        onPick: () => mode.raise(id, step + 1),
      ),
    if (step > 0)
      DetailMenuEntry(
        key: const ValueKey('detail-lower-picture'),
        icon: Icons.vertical_align_bottom_rounded,
        label: l.tvLowerPicture,
        onPick: () => mode.raise(id, 0),
      ),
  ];
}
