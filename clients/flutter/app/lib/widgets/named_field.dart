// SPDX-License-Identifier: MPL-2.0
import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

/// The one shape of a search field (DSN-053): a capsule, as the bar above it.
/// The radius is half a field's height: with a larger one the arcs of the
/// outline fall apart.
InputDecoration searchDecoration({
  required String hintText,
  required Widget prefixIcon,
  Widget? suffixIcon,
  bool isDense = false,
}) {
  OutlineInputBorder capsule(BorderSide side) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(isDense ? 22 : 26),
    borderSide: side,
  );
  return InputDecoration(
    isDense: isDense,
    hintText: hintText,
    prefixIcon: Padding(
      padding: const EdgeInsetsDirectional.only(start: 6),
      child: prefixIcon,
    ),
    suffixIcon: suffixIcon == null
        ? null
        : Padding(
            padding: const EdgeInsetsDirectional.only(end: 4),
            child: suffixIcon,
          ),
    border: capsule(BorderSide.none),
    enabledBorder: capsule(BorderSide.none),
    focusedBorder: capsule(BorderSide(color: KColors.accentSoft, width: 2)),
  );
}

/// A text field that only has a hint: once something is typed the hint is
/// gone, and a screen reader would say no name at all (BUG-210).
class NamedField extends StatelessWidget {
  const NamedField({
    super.key,
    required this.name,
    required this.controller,
    required this.child,
  });

  final String name;
  final TextEditingController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, field) => Semantics(
      // While the field is empty its hint is the name.
      label: controller.text.isEmpty ? null : name,
      child: field,
    ),
    child: child,
  );
}
