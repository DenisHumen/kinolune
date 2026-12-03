// SPDX-License-Identifier: MPL-2.0
//
// SUB-002 (ADR-0136 §2): the one "Kinolune+" badge of the app and the hidden
// place for the account in Settings and About. Until the subscription
// launches (M13) both build nothing: the app has no paid buttons or labels,
// and everything free works without an account. Features never check "is
// this user paying" themselves: the core's `Entitlements` decides, and the
// UI shows this badge only where a feature needs our backend. How the
// subscription may be bought in this build (store billing only in store
// builds, never a web link there) is `StorePayments.plusPurchase`
// (store_payments.dart, LEGAL-008).

import 'package:material_ui/material_ui.dart';

import '../branding.dart';
import '../plus/plus_store_button.dart';

/// Whether the subscription has launched (M13). Until then nothing paid is
/// shown, whatever the entitlements say.
const kKinolunePlusLaunched = false;

/// Test override of [kKinolunePlusLaunched]; null — the build's value.
@visibleForTesting
bool? debugKinolunePlusLaunched;

bool get _launched => debugKinolunePlusLaunched ?? kKinolunePlusLaunched;

/// Whether Kinolune+ has launched in this build (or in this test): features
/// with a hidden paid choice (the beta update channel, SUB-008) offer it
/// only then, and only with their entitlement.
bool get kinolunePlusLaunched => _launched;

/// The "Kinolune+" label next to a feature that needs our backend. Shown
/// only after the launch and only while the feature is not [entitled]
/// (an entitled user does not need the reminder).
class KinolunePlusBadge extends StatelessWidget {
  const KinolunePlusBadge({super.key, this.entitled = false});

  /// Whether `Entitlements` allows the feature for this user.
  final bool entitled;

  @override
  Widget build(BuildContext context) {
    if (!_launched || entitled) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('kinolune-plus-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        kPlusName,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: scheme.onPrimaryContainer),
      ),
    );
  }
}

/// The subscription's name as a title (the paywall, SUB-016): the one
/// place besides the badge that spells it.
class KinolunePlusName extends StatelessWidget {
  const KinolunePlusName({super.key, this.style});

  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(kPlusName, style: style);
}

/// Where the account and the subscription live in Settings and About.
/// Builds nothing before the launch (M13). After it: the name and, in store
/// builds with the store's billing, the button to the paywall (SUB-016,
/// [PlusStoreButton]); full builds never offer store purchases (ADR-0208).
class KinolunePlusAccountSlot extends StatelessWidget {
  const KinolunePlusAccountSlot({super.key});

  @override
  Widget build(BuildContext context) {
    if (!_launched) return const SizedBox.shrink();
    // SUB-010 fills the rest in (sign-in, plan, manage).
    return const Padding(
      key: ValueKey('kinolune-plus-account'),
      padding: EdgeInsets.symmetric(vertical: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [KinolunePlusBadge(), PlusStoreButton()],
        ),
      ),
    );
  }
}
