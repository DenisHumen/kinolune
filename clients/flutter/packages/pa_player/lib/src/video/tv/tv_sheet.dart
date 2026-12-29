// SPDX-License-Identifier: MPL-2.0
//
// The parts of the sheet of the player of a TV (DSN-068,
// docs/design/tv-mode.md 10.5): what to choose lies in a row of tiles, what
// to adjust in a row under it, so that the sheet stays under a third of the
// screen and the film goes on above it. The choices themselves are those of
// the panels (osd_panels.dart).

import 'package:flutter/material.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../ui/focus_button.dart';
import '../../ui/focus_look.dart';
import '../../ui/tokens.dart';

double _px(double pixels) => pixels / 2;

/// One thing to choose, made of the row that offers it elsewhere.
class TvSheetTile extends StatefulWidget {
  const TvSheetTile({super.key, required this.row, required this.width});

  final FocusListRow row;
  final double width;

  /// A picture leaves its words as much room as others have.
  static double widthFor(List<FocusListRow> rows) =>
      _px(rows.any((r) => r.leading != null && r.leading is! Icon) ? 540 : 400);

  /// Grows with large text.
  static double heightOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(_px(112)).clamp(_px(112), 100);

  @override
  State<TvSheetTile> createState() => _TvSheetTileState();
}

class _TvSheetTileState extends State<TvSheetTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final lit = _focused && PlayerFocusLook.of(context);
    final fg = lit ? PaTokens.focusLabel : PaTokens.text;
    final second = row.subtitle ?? row.value;
    return Semantics(
      button: true,
      selected: row.selected,
      child: FocusableActionDetector(
        autofocus: row.autofocus,
        mouseCursor: SystemMouseCursors.click,
        onFocusChange: (v) {
          setState(() => _focused = v);
          if (v) {
            Scrollable.ensureVisible(
              context,
              alignment: .5,
              duration: PaMotion.of(
                context,
              ).duration(const Duration(milliseconds: 150)),
            );
          }
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              row.onPressed?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: row.onPressed,
          child: Container(
            width: widget.width,
            padding: EdgeInsets.symmetric(horizontal: _px(24)),
            decoration: BoxDecoration(
              color: lit
                  ? PaTokens.focusRing
                  : PaTokens.text.withValues(alpha: row.selected ? .16 : .08),
              borderRadius: BorderRadius.circular(_px(24)),
            ),
            child: Row(
              children: [
                if (row.leading case final leading?) ...[
                  IconTheme.merge(
                    data: IconThemeData(color: fg, size: _px(40)),
                    child: leading,
                  ),
                  SizedBox(width: _px(16)),
                ],
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.title,
                        maxLines: second == null ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: fg,
                          fontSize: _px(30),
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (second != null)
                        Text(
                          second,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: lit
                                ? PaTokens.focusLabel.withValues(alpha: .7)
                                : PaTokens.textSecondary,
                            fontSize: _px(25),
                            height: 1.3,
                          ),
                        ),
                    ],
                  ),
                ),
                if (row.selected)
                  Icon(Icons.check_rounded, color: fg, size: _px(36)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The tiles in a row; the chosen one is in sight at once.
class TvSheetTiles extends StatefulWidget {
  const TvSheetTiles({super.key, required this.rows});

  final List<FocusListRow> rows;

  @override
  State<TvSheetTiles> createState() => _TvSheetTilesState();
}

class _TvSheetTilesState extends State<TvSheetTiles> {
  static double get _gap => _px(16);

  late final _scroll = ScrollController(
    initialScrollOffset: () {
      final at = widget.rows.indexWhere((r) => r.autofocus);
      return at < 2
          ? 0.0
          : (at - 1) * (TvSheetTile.widthFor(widget.rows) + _gap);
    }(),
  );

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = TvSheetTile.widthFor(widget.rows);
    return SizedBox(
      height: TvSheetTile.heightOf(context),
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        itemCount: widget.rows.length,
        separatorBuilder: (_, _) => SizedBox(width: _gap),
        itemBuilder: (_, i) => TvSheetTile(
          key: widget.rows[i].key,
          row: widget.rows[i],
          width: width,
        ),
      ),
    );
  }
}

/// What to adjust, side by side.
class TvSheetControls extends StatelessWidget {
  const TvSheetControls({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        for (final child in children)
          Padding(
            padding: EdgeInsets.only(right: _px(16)),
            child: SizedBox(width: _px(600), child: child),
          ),
      ],
    ),
  );
}
