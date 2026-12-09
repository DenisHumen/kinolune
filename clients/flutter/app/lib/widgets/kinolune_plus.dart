// SPDX-License-Identifier: MPL-2.0
//
// SUB-002 (ADR-0136 §2): the one "Kinolune+" badge of the app and the hidden
// place for the account in Settings and About. Until Kinolune+ is on sale
// (SUB-035, `plus/plus_availability.dart`: a backend for the build's payment
// mode and the remote flag `plus.enabled`) both build nothing: the app has no paid buttons or labels,
// and everything free works without an account. Features never check "is
// this user paying" themselves: the core's `Entitlements` decides, and the
// UI shows this badge only where a feature needs our backend. How the
// subscription may be bought in this build (store billing only in store
// builds, never a web link there) is `StorePayments.plusPurchase`
// (store_payments.dart, LEGAL-008).

import 'package:material_ui/material_ui.dart';

import '../account/account_controller.dart';
import '../account/account_screen.dart';
import '../billing/plus_checkout.dart';
import '../branding.dart';
import '../l10n/l10n.dart';
import '../plus/plus_availability.dart';
import '../plus/plus_entitlements.dart';
import '../plus/plus_store.dart';
import '../plus/plus_store_button.dart';
import '../services/app_services.dart';
import '../services/external_links.dart';
import 'settings_tiles.dart';

/// Test override of Kinolune+ being on sale ([PlusAvailability.selling]
/// and [PlusAvailability.active] both); null — the build and remote config.
@visibleForTesting
bool? debugKinolunePlusLaunched;

bool get _launched => debugKinolunePlusLaunched ?? plusAvailability.selling;

/// Whether Kinolune+ is on sale now (SUB-035: the build has a backend for
/// its payment mode and the remote config's `plus.enabled` is on). Purchase
/// places — buttons, the paywall entry, hidden paid choices of features
/// like the beta update channel (SUB-008) — show only then.
bool get kinolunePlusLaunched => _launched;

/// Whether entitlements of Kinolune+ work in this build (a backend for the
/// payment mode). Not affected by the remote kill-switch: what the user paid
/// for keeps working while selling is stopped.
bool get kinolunePlusActive =>
    debugKinolunePlusLaunched ?? plusAvailability.active;

/// Whether this user's Kinolune+ grant allows [feature] now (a name from
/// `kPlusFeatures`); false where entitlements do not work in this build.
bool kinolunePlusAllows(String feature) =>
    kinolunePlusActive && plusEntitlements.allows(feature);

/// Whether this user has a Kinolune+ grant now (store or our backend).
bool get _hasGrant =>
    kinolunePlusActive && plusEntitlements.value.source != PlusGrantSource.none;

/// The "Kinolune+" label next to a feature that needs our backend. Shown
/// only after the launch and only while the feature is not [entitled]
/// (an entitled user does not need the reminder).
class KinolunePlusBadge extends StatelessWidget {
  const KinolunePlusBadge({super.key, this.entitled = false});

  /// Whether `Entitlements` allows the feature for this user.
  final bool entitled;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: plusAvailability,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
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
/// Builds nothing while Kinolune+ is not on sale, except for a user who has
/// a subscription (the account row only, SUB-035). On sale: a row that opens the
/// cloud account screen (SUB-010) and, below it, the purchase buttons — in
/// store builds with the store's billing the button to the paywall
/// (SUB-016, [PlusStoreButton]); in full builds with a signed-in account the
/// button to the site's checkout (ADR-0218). Full builds never offer store
/// purchases (ADR-0208).
class KinolunePlusAccountSlot extends StatelessWidget {
  const KinolunePlusAccountSlot({super.key, this.checkoutLink});

  /// Issues the account-link token for the web checkout; defaults to
  /// [plusCheckoutLinkIssuer] (null until the cloud account sign-in).
  final CheckoutLinkIssuer? checkoutLink;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([plusAvailability, plusEntitlements]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    // SUB-035: on sale — the account and the purchase buttons; sale stopped
    // by the remote kill-switch — only the account of a user who has paid
    // (to manage or cancel the subscription), never a purchase button.
    final selling = _launched;
    if (!selling && !_hasGrant) return const SizedBox.shrink();
    final issuer = checkoutLink ?? plusCheckoutLinkIssuer;
    return Padding(
      key: const ValueKey('kinolune-plus-account'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsTile(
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
          if (selling)
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const PlusStoreButton(), // store builds: IAP (SUB-016)
                  if (plusWebCheckoutAllowed && issuer != null)
                    _GetPlusButton(
                      issuer: issuer,
                    ), // full builds: site checkout
                ],
              ),
            ),
          if (selling && plusAvailability.sandbox)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                context.l10n.plusSandboxNote,
                key: const ValueKey('kinolune-plus-sandbox'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

/// "Get Kinolune+" (full builds): asks the backend for a link token and
/// opens the site's checkout in the browser.
class _GetPlusButton extends StatefulWidget {
  const _GetPlusButton({required this.issuer});

  final CheckoutLinkIssuer issuer;

  @override
  State<_GetPlusButton> createState() => _GetPlusButtonState();
}

class _GetPlusButtonState extends State<_GetPlusButton> {
  bool _busy = false;

  Future<void> _open() async {
    final languageCode = Localizations.localeOf(context).languageCode;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = context.l10n.plusCheckoutFailed;
    setState(() => _busy = true);
    var opened = false;
    try {
      final token = await widget.issuer();
      final url = token == null
          ? null
          : plusCheckoutUri(linkToken: token, languageCode: languageCode);
      if (url != null) opened = await openExternalLink(url);
    } catch (_) {
      opened = false;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (!opened) messenger?.showSnackBar(SnackBar(content: Text(failed)));
  }

  @override
  Widget build(BuildContext context) => FilledButton(
    key: const ValueKey('kinolune-plus-get'),
    onPressed: _busy ? null : _open,
    child: Text(context.l10n.plusCheckoutGet(kPlusName)),
  );
}
