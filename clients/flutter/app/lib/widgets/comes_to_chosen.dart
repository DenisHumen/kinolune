// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/widgets.dart';

import 'tv_focus.dart' show TvFocus;

/// Choices in a row (answers of a form, tabs): Up and Down of a remote come
/// to the one that is chosen, not to the nearest on the screen (BUG-821,
/// BUG-825). What asks for the focus by itself gets it where it asked.
class ComesToChosen extends StatefulWidget {
  const ComesToChosen({
    super.key,
    required this.chosen,
    required this.count,
    required this.child,
  });

  /// The chosen one of [count]; negative: none.
  final int chosen;

  /// How many choices there are, each with one element to focus.
  final int count;
  final Widget child;

  @override
  State<ComesToChosen> createState() => _ComesToChosenState();
}

class _ComesToChosenState extends State<ComesToChosen> {
  final _row = FocusNode(
    debugLabel: 'choices',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    TvFocus.choices.add(_row);
  }

  void _entered(bool inside) {
    if (!inside || !TvFocus.byRow || widget.chosen < 0) return;
    final choices = _row.traversalDescendants.toList();
    if (choices.length != widget.count) return;
    final chosen = choices[widget.chosen];
    if (!chosen.hasPrimaryFocus) chosen.requestFocus();
  }

  @override
  void dispose() {
    TvFocus.choices.remove(_row);
    _row.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _row,
    includeSemantics: false,
    onFocusChange: _entered,
    child: widget.child,
  );
}
