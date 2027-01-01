// SPDX-License-Identifier: MPL-2.0
//
// «Поднять картинку» (DSN-067, docs/design/tv-mode.md 3.1): a face may stand
// where the words and the cards are, and nothing here knows a face. The
// person moves the large picture of a title up, a step at a time; it stands
// the same on Home and on the page of the title, or it would jump between
// them.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../l10n/l10n.dart';
import '../../screens/detail_actions.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart' show KDensity;
import '../../widgets/hero_art.dart' show HeroFadeOut;
import '../home/tv_first_row.dart' show TvFirstPlan;
import '../parts/tv_light.dart';
import '../parts/tv_parts.dart' show tvPx;

/// How far the steps go, shares of the screen's height. Further than the last
/// one the dark over the lower part no longer hides where the picture ends.
const tvRaiseSteps = [0.0, .08, .15, .22];

/// How far, a share of the height, a picture with its details in [band] goes
/// up by itself, so that they stand in the free window of the first screen,
/// between the bar and the row (docs/design/tv-mode.md 3.1). A band taller
/// than the window begins under the bar: the eyes are mostly in the upper
/// half of a face.
double tvLift(TvBand? band, Size size) {
  if (band == null) return 0;
  final h = size.height;
  final low = TvFirstPlan(size).rowTop - tvPx(24);
  final need = band.bottom * h - low;
  final room = math.max(0.0, band.top * h - tvPx(132));
  final up = math.min(need, room) / h;
  // A hair is not worth a move.
  return up < .02 ? 0 : math.min(up, tvRaiseSteps.last);
}

/// The large picture at [url] of the title [id], as high as it belongs and as
/// it was raised.
class TvRaised extends StatefulWidget {
  const TvRaised({
    super.key,
    required this.id,
    required this.url,
    required this.child,
  });

  final String id;

  /// Null or empty: no wide picture, it stands.
  final String? url;
  final Widget child;

  @override
  State<TvRaised> createState() => _TvRaisedState();
}

class _TvRaisedState extends State<TvRaised> {
  TvBand? _band;
  bool? _tv;

  bool get _wide => (widget.url ?? '').isNotEmpty;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tv = KDensity.of(context).isTv;
    if (tv == _tv) return;
    _tv = tv;
    _look();
  }

  @override
  void didUpdateWidget(TvRaised oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.id != widget.id) _look();
  }

  void _look() {
    if (!(_tv ?? false) || !_wide) {
      _band = null;
      return;
    }
    final known = TvSoftMap.peek(widget.url, widget.id);
    _band = known?.band;
    if (known == null) unawaited(_measure());
  }

  Future<void> _measure() async {
    final url = widget.url, id = widget.id;
    final band = (await TvSoftMap.of(url, id))?.band;
    if (!mounted || widget.url != url || widget.id != id || !(_tv ?? false)) {
      return;
    }
    if (band != _band) setState(() => _band = band);
  }

  @override
  Widget build(BuildContext context) {
    if (!KDensity.of(context).isTv) return widget.child;
    final size = MediaQuery.sizeOf(context);
    final motion = PaMotion.of(context);
    final lift = tvLift(_band, size);
    return ValueListenableBuilder<Map<String, int>>(
      valueListenable: Services.of(context).tvMode.raised,
      child: widget.child,
      builder: (context, raised, child) => TweenAnimationBuilder<double>(
        tween: Tween(
          end: math.min(
            tvRaiseSteps.last,
            lift + tvRaiseSteps[raised[widget.id] ?? 0],
          ),
        ),
        duration: motion.reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        child: child,
        // The same widgets at any height: the picture is not loaded again.
        builder: (context, up, child) => Transform.translate(
          offset: Offset(0, -up * size.height),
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
