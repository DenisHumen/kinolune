// SPDX-License-Identifier: MPL-2.0
//
// «Приглушать просмотренное» (UI-068): the artwork of a fully watched
// movie, show or episode is a little greyer — lower saturation and
// brightness — so what is left to watch stands out, and it comes back to
// full colour while the card is focused or under the pointer. One place
// for every grid and row: PosterCard, LandscapeCard and the episode still
// (WatchedStill) wrap their artwork in [WatchedDim]. The «✓» and the
// screen-reader «просмотрено» stay with the card whatever the setting, so
// colour is never the only signal.
//
// UI-037 is untouched: a started still keeps its sharp and blurred parts;
// only a watched one is muted, and by colour, not by blur.

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../library/watched_episodes.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';

/// Saturation of a muted card (1 — as is, 0 — grey).
const watchedDimSaturation = .45;

/// Brightness of a muted card (1 — as is).
const watchedDimBrightness = .72;

/// The colour matrix of a card muted by [amount] (0 — as is, 1 — fully
/// muted): saturation and brightness go down together.
List<double> watchedDimMatrix(double amount) {
  final t = amount.clamp(0.0, 1.0);
  final s = 1 - (1 - watchedDimSaturation) * t;
  final b = 1 - (1 - watchedDimBrightness) * t;
  // Rec. 709 luma: the grey a colour fades towards.
  const lr = .2126, lg = .7152, lb = .0722;
  final g = 1 - s;
  return [
    b * (s + g * lr), b * g * lg, b * g * lb, 0, 0, //
    b * g * lr, b * (s + g * lg), b * g * lb, 0, 0, //
    b * g * lr, b * g * lg, b * (s + g * lb), 0, 0, //
    0, 0, 0, 1, 0,
  ];
}

/// The same on a TV: the colour goes and the brightness stays, for the dark
/// of every card out of the focus (TvShade) lies over it, and two of them
/// would lose a dark poster in the room.
List<double> watchedDimMatrixTv(double amount) {
  final b = 1 - (1 - watchedDimBrightness) * amount.clamp(0.0, 1.0);
  final m = watchedDimMatrix(amount);
  return [for (final (i, v) in m.indexed) i % 5 < 3 && i < 15 ? v / b : v];
}

/// Mutes [child] while [watched] and not [highlighted], when «Приглушать
/// просмотренное» is on. The change is animated (instant with Reduce
/// Motion). The widget tree is the same whether the card is watched or
/// not, so a title that turns watched (or the first watched ids arriving
/// at start) never mounts its artwork again; in full colour no filter
/// layer is painted at all.
class WatchedDim extends StatelessWidget {
  const WatchedDim({
    super.key,
    required this.watched,
    required this.highlighted,
    required this.child,
  });

  final bool watched;

  /// Focused or under the pointer: full colour.
  final bool highlighted;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final setting = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier
        ?.dimWatched;
    if (setting == null) {
      return _animated(context, on: watched && !highlighted);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: setting,
      builder: (context, enabled, _) =>
          _animated(context, on: watched && enabled && !highlighted),
    );
  }

  Widget _animated(BuildContext context, {required bool on}) =>
      TweenAnimationBuilder<double>(
        tween: Tween(end: on ? 1 : 0),
        duration: PaMotion.of(context).duration(KMotion.focus),
        curve: Curves.easeOut,
        builder: (context, amount, child) => WatchedDimLayer(
          amount: amount,
          matrix: KDensity.of(context).isTv
              ? watchedDimMatrixTv
              : watchedDimMatrix,
          child: child!,
        ),
        child: child,
      );
}

/// [child] muted by [amount] (0 — as is, 1 — muted). At 0 the child is
/// painted directly, without a colour filter layer.
class WatchedDimLayer extends SingleChildRenderObjectWidget {
  const WatchedDimLayer({
    super.key,
    required this.amount,
    this.matrix = watchedDimMatrix,
    required Widget super.child,
  });

  final double amount;

  /// How [amount] changes the colours.
  final List<double> Function(double amount) matrix;

  @override
  RenderWatchedDim createRenderObject(BuildContext context) =>
      RenderWatchedDim(amount, matrix);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderWatchedDim renderObject,
  ) => renderObject
    ..amount = amount
    ..matrix = matrix;
}

/// The render object of [WatchedDimLayer].
class RenderWatchedDim extends RenderProxyBox {
  RenderWatchedDim(this._amount, this._matrix);

  List<double> Function(double amount) _matrix;
  set matrix(List<double> Function(double amount) v) {
    if (v == _matrix) return;
    _matrix = v;
    markNeedsPaint();
  }

  double _amount;
  double get amount => _amount;
  set amount(double v) {
    if (v == _amount) return;
    final layered = _amount > 0;
    _amount = v;
    if (layered != v > 0) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null && _amount > 0;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    if (_amount <= 0) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    layer = context.pushColorFilter(
      offset,
      ColorFilter.matrix(_matrix(_amount)),
      super.paint,
      oldLayer: layer as ColorFilterLayer?,
    );
  }
}

/// Whether the movie or show [id] is fully watched (UI-068), from
/// [AppServices.watchedTitles]; rebuilds [builder] when that changes.
/// Without app services (isolated widget tests) nothing is watched.
class WatchedTitleBuilder extends StatelessWidget {
  const WatchedTitleBuilder({
    super.key,
    required this.id,
    required this.builder,
  });

  final String id;
  final Widget Function(BuildContext context, bool watched) builder;

  @override
  Widget build(BuildContext context) {
    final titles = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier
        ?.watchedTitles;
    if (titles == null) return builder(context, false);
    return ValueListenableBuilder<Set<String>>(
      valueListenable: titles,
      builder: (context, ids, _) => builder(context, ids.contains(id)),
    );
  }
}

/// Whether the episode [id] is watched (UI-068), from
/// [AppServices.watchedEpisodes] — one shared lookup for every episode
/// card outside the Show page (search), kept up to date while the card is
/// shown. Without app services nothing is watched.
class WatchedEpisodeBuilder extends StatefulWidget {
  const WatchedEpisodeBuilder({
    super.key,
    required this.id,
    required this.builder,
  });

  final String id;
  final Widget Function(BuildContext context, bool watched) builder;

  @override
  State<WatchedEpisodeBuilder> createState() => _WatchedEpisodeBuilderState();
}

class _WatchedEpisodeBuilderState extends State<WatchedEpisodeBuilder> {
  WatchedEpisodes? _source;
  String? _id;
  ValueListenable<bool>? _watched;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(WatchedEpisodeBuilder old) {
    super.didUpdateWidget(old);
    _follow();
  }

  void _follow() {
    final source = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier
        ?.watchedEpisodes;
    if (identical(source, _source) && _id == widget.id) return;
    _release();
    _source = source;
    _id = widget.id;
    _watched = source?.watch(widget.id);
  }

  void _release() {
    final id = _id;
    if (id != null) _source?.release(id);
    _source = null;
    _id = null;
    _watched = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final watched = _watched;
    if (watched == null) return widget.builder(context, false);
    return ValueListenableBuilder<bool>(
      valueListenable: watched,
      builder: (context, w, _) => widget.builder(context, w),
    );
  }
}
