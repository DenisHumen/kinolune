// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';

import '../services/app_services.dart';

/// Shows [child] unless the active profile is restricted (BUG-297): notices
/// that ask for a decision (what a file is, what may leave the device, a new
/// server or device) wait for the parent's profile. Nothing is answered for
/// the parent while they are hidden.
class GrownUpsOnly extends StatelessWidget {
  const GrownUpsOnly({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ctl = Services.of(context).profileControl;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) => ctl.restricted ? const SizedBox.shrink() : child,
    );
  }
}
