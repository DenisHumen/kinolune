// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: the way into the Kinolune+ paywall of store builds. Builds
// nothing unless `StorePayments.plusPurchase` allows the store's billing
// (ADR-0208: store builds only, and only where the store's billing exists),
// so full builds never show it; their web checkout is SUB-010's button.
// The launch flag is the caller's (KinolunePlusAccountSlot).

import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart';

import '../account/account_controller.dart';
import '../account/account_entry.dart' show openAccount;
import '../config.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../store_payments.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/kinolune_plus.dart' show plusOpenLabel;
import 'account_bound_billing.dart';
import 'plus_paywall.dart';
import 'plus_store.dart';

/// The store billing the paywall may use in this build, or null when
/// Kinolune+ is not sold through a store here.
PurchaseBackend? plusStoreBillingForPaywall() {
  final billing = plusBilling();
  final channel = StorePayments.plusPurchase(
    storeBillingAvailable: billing != null,
  );
  return channel == PaymentChannel.storeBilling ? billing : null;
}

/// Opens the paywall over [billing] (the account screen's "subscribe" hook
/// of SUB-010 can call it too). With a cloud account the purchases are tied
/// to it and claimed with our backend (SUB-033).
Future<void> openPlusPaywall(BuildContext context, PurchaseBackend billing) {
  final account = AppConfig.accountBackendUrl.isEmpty
      ? null
      : sharedAccountController(Services.read(context).secureStore);
  // BUG-498: a blocked account cannot use what it would pay for. Its page
  // says why it is blocked and until when.
  if (account?.account?.ban != null) {
    openAccount(context);
    return Future.value();
  }
  // One for the page, made outside the builder: the route is built again
  // when the phone turns, and a new one would never be started.
  final controller = plusController(accountBoundBilling(context, billing));
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (route) => PlusPaywall(
        controller: controller,
        account: account,
        onSignIn: () => openAccount(route),
      ),
    ),
  );
}

/// "Subscribe" next to the badge in store builds: opens the paywall.
class PlusStoreButton extends StatelessWidget {
  const PlusStoreButton({super.key, this.lens = false});

  /// The one main action of its page (the locked achievements), not a row of
  /// the settings.
  final bool lens;

  @override
  Widget build(BuildContext context) {
    final billing = plusStoreBillingForPaywall();
    if (billing == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: plusEntitlements,
      builder: (context, _) => KButton(
        key: const ValueKey('kinolune-plus-open'),
        primary: !KDensity.of(context).isTv,
        lens: lens,
        autofocus: lens && KDensity.of(context).isTv,
        icon: lens ? Icons.add_rounded : null,
        onPressed: () => openPlusPaywall(context, billing),
        label: plusOpenLabel(context.l10n),
      ),
    );
  }
}
