// SPDX-License-Identifier: MPL-2.0
import 'package:material_ui/material_ui.dart';

/// A choice of a [SimpleDialog]. Material's own is only a tappable area: a
/// screen reader read its text and did not say that it can be pressed
/// (BUG-312).
class DialogOption extends SimpleDialogOption {
  const DialogOption({super.key, super.onPressed, super.padding, super.child});

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onPressed != null,
    child: super.build(context),
  );
}
