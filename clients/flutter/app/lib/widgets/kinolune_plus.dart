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

import '../account/account_controller.dart';
import '../account/account_screen.dart';
import '../branding.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import 'settings_tiles.dart';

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

/// Where the account and the subscription live in Settings and About: a
/// row that opens the account screen (SUB-010). Builds nothing before the
/// launch (M13).
class KinolunePlusAccountSlot extends StatelessWidget {
  const KinolunePlusAccountSlot({super.key});

  @override
  Widget build(BuildContext context) {
    if (!_launched) return const SizedBox.shrink();
    return Padding(
      key: const ValueKey('kinolune-plus-account'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SettingsTile(
        icon: Icons.account_circle_outlined,
        title: context.l10n.accountTitle,
        trailing: const KinolunePlusBadge(),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => AccountScreen(
              controller: sharedAccountController(
                Services.read(context).secureStore,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
