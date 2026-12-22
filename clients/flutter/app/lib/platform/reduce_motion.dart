// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import 'mac_accessibility.dart';
import 'tooltip_names.dart';

/// BUG-134: the system's «Reduce Motion» of iOS for every screen.
///
/// Flutter reports Android's «Remove animations» as
/// [MediaQueryData.disableAnimations] and Apple's «Reduce Motion» only as
/// [MediaQueryData.reduceMotion]. The app, `PaMotion` and the player ask for
/// the first one, so on an iPhone and an iPad the setting did nothing. Under
/// this widget either of them sets `disableAnimations`. On a Mac Flutter
/// reports nothing, so its settings come from [MacAccessibility] (BUG-211).
///
/// It reaches only code that reads [MediaQuery]; Flutter's own animations
/// follow [ReduceMotionBinding].
class SystemReduceMotion extends StatelessWidget {
  const SystemReduceMotion({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    // Always the same tree: turning the setting on keeps every state.
    return ValueListenableBuilder(
      valueListenable: MacAccessibility.instance,
      builder: (context, mac, child) => MediaQuery(
        data: data.copyWith(
          disableAnimations:
              data.disableAnimations || data.reduceMotion || mac.reduceMotion,
          accessibleNavigation: data.accessibleNavigation || mac.voiceOver,
        ),
        child: child!,
      ),
      child: child,
    );
  }
}

/// The other half of [SystemReduceMotion]: an [AnimationController] asks the
/// binding, not [MediaQuery], so sheets, menus, snack bars and expansion
/// tiles of Flutter itself ran in full on iOS. With this mixin they are cut
/// short exactly as with Android's «Remove animations».
///
/// A controller that times something the person reads must opt out with
/// [AnimationBehavior.preserve].
mixin ReduceMotionBinding on SemanticsBinding {
  @override
  bool get disableAnimations =>
      super.disableAnimations ||
      platformDispatcher.accessibilityFeatures.reduceMotion ||
      MacAccessibility.instance.value.reduceMotion;
}

/// The app's binding; `main` creates it before anything else.
class KinoluneBinding extends WidgetsFlutterBinding
    with ReduceMotionBinding, TooltipNamesBinding {
  /// Creates the binding unless there is one (an integration test brings its
  /// own before it calls `main`).
  static WidgetsBinding ensureInitialized() {
    try {
      return WidgetsBinding.instance;
    } on Error {
      return KinoluneBinding();
    }
  }
}
