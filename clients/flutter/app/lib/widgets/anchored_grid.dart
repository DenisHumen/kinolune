// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// A [SliverGrid] that keeps its place when its tiles change size (UI-080): an
/// iPhone Duo opened in the middle of the library has other columns, and the
/// same scroll offset would show other titles. The first row on the screen
/// stays the first. For phones and tablets, which change their screen at once;
/// a window dragged by its edge keeps the plain offset.
class AnchoredSliverGrid extends StatefulWidget {
  const AnchoredSliverGrid({
    super.key,
    required this.gridDelegate,
    required this.delegate,
  });

  final SliverGridDelegate gridDelegate;
  final SliverChildDelegate delegate;

  @override
  State<AnchoredSliverGrid> createState() => _AnchoredSliverGridState();
}

class _AnchoredSliverGridState extends State<AnchoredSliverGrid> {
  SliverGridLayout? _layout;

  /// What stands above the grid.
  double _before = 0;

  /// The tile at the top, how much of it has gone, and the offset it was put
  /// at. It stays the same tile through a whole resize, until someone scrolls.
  int _tile = 0;
  double _gone = 0;
  double? _at;
  bool _jumping = false;

  void _follow(SliverConstraints c, ScrollPosition? position) {
    final now = widget.gridDelegate.getLayout(c);
    final was = _layout;
    if (was != null && position != null) {
      final a = was.getGeometryForChildIndex(0);
      final b = now.getGeometryForChildIndex(0);
      if (a.crossAxisExtent != b.crossAxisExtent ||
          a.mainAxisExtent != b.mainAxisExtent) {
        _keep(was, now, c.precedingScrollExtent, position);
      }
    }
    _layout = now;
    _before = c.precedingScrollExtent;
  }

  void _keep(
    SliverGridLayout was,
    SliverGridLayout now,
    double before,
    ScrollPosition position,
  ) {
    if (!position.hasPixels) return;
    if (!_jumping && position.pixels != _at) {
      final offset = position.pixels - _before;
      // The page still shows what is above the grid.
      if (offset <= 0) return;
      _tile = was.getMinChildIndexForScrollOffset(offset);
      final tile = was.getGeometryForChildIndex(_tile);
      _gone = tile.mainAxisExtent <= 0
          ? 0
          : ((offset - tile.scrollOffset) / tile.mainAxisExtent).clamp(0, 1);
    }
    final tile = now.getGeometryForChildIndex(_tile);
    _at = before + tile.scrollOffset + _gone * tile.mainAxisExtent;
    if (_jumping) return;
    _jumping = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumping = false;
      if (!mounted || !position.hasContentDimensions) return;
      _at = _at!.clamp(position.minScrollExtent, position.maxScrollExtent);
      if (position.pixels != _at) position.jumpTo(_at!);
    });
  }

  @override
  Widget build(BuildContext context) {
    // One widget for every scroll offset: the tiles are not built again.
    final grid = SliverGrid(
      gridDelegate: widget.gridDelegate,
      delegate: widget.delegate,
    );
    if (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.android) {
      return grid;
    }
    final position = Scrollable.maybeOf(context)?.position;
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        _follow(constraints, position);
        return grid;
      },
    );
  }
}
