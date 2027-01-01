// SPDX-License-Identifier: MPL-2.0
//
// BUG-488: Apple and Google stand on the very first pages, the first run and
// a Home without films, on a phone, a tablet and a computer. One press goes
// straight to that sign-in, and the person's other devices bring the rest;
// the ways without an account stand below. A TV is signed in from a phone
// and keeps its own pages.

import 'package:material_ui/material_ui.dart';

import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import 'account_backend.dart';
import 'account_controller.dart';
import 'account_entry.dart';
import 'sign_in_button.dart';
import 'sign_in_ways.dart';

/// Tells [builder] whether the sign-in leads here: this build has accounts,
/// nobody is signed in and no other device is connected yet.
class SignInFirst extends StatelessWidget {
  const SignInFirst({super.key, required this.builder});

  final Widget Function(BuildContext context, bool first) builder;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final account =
        !accountOffered ||
            KDensity.of(context).isTv ||
            !services.sync.available ||
            services.sync.paired
        ? null
        : sharedAccountController(services.secureStore);
    // BUG-495: one shape in every case. A page that is let in by another
    // device keeps its state, or nobody would hear that it is done.
    return ListenableBuilder(
      listenable: account ?? const AlwaysStoppedAnimation<double>(0),
      builder: (context, _) => builder(context, switch (account?.phase) {
        AccountPhase.signedOut || AccountPhase.waitingForBrowser => true,
        AccountPhase.signedIn || AccountPhase.unavailable || null => false,
      }),
    );
  }
}

/// The two buttons. Our backend is not asked which of them it takes before
/// one is pressed: nothing leaves the device for looking at a page.
class StartSignIn extends StatelessWidget {
  const StartSignIn({
    super.key,
    this.onWatch,
    this.onAlone,
    this.maxWidth = 360,
  });

  /// See [openAccount].
  final VoidCallback? onWatch;
  final VoidCallback? onAlone;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxWidth),
    child: SignInButtons(
      ways: signInWaysHere(const {
        AccountProvider.apple,
        AccountProvider.google,
      }),
      onSignIn: (way) =>
          openAccount(context, onWatch: onWatch, onAlone: onAlone, start: way),
    ),
  );
}
