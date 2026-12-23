// SPDX-License-Identifier: MPL-2.0
import 'package:material_ui/material_ui.dart';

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
