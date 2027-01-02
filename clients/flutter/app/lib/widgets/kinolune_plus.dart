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
import 'package:intl/intl.dart' show DateFormat;
import 'package:pa_purchases/pa_purchases.dart';

import '../account/account_backend.dart' show SubscriptionStatus;
import '../account/account_controller.dart';
import '../account/account_entry.dart';
import '../billing/plus_checkout.dart';
import '../branding.dart';
import '../l10n/l10n.dart';
import '../plus/account_bound_billing.dart';
import '../plus/plus_availability.dart';
import '../plus/plus_entitlements.dart' show PlusGrantSource;
import '../plus/plus_purchase_controller.dart';
import '../plus/plus_store.dart';
import '../plus/plus_store_button.dart';
import '../services/app_services.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import 'focusable.dart';
import 'k_panel.dart';
import 'logo.dart';
import 'settings_tiles.dart' show SettingsFound;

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

/// Whether a store's billing may be asked in this build: its mode fits its
/// backend (SUB-035), whether or not anything is on sale now.
bool get kinolunePlusPayments =>
    debugKinolunePlusLaunched ?? plusAvailability.paymentsConfigured;

/// Whether this person's Kinolune+ gives [feature] now (a name from
/// `kPlusFeatures`): bought in this device's store, or on the signed-in
/// account (a gift, the web, another device). False where entitlements do
/// not work in this build. What to show only: our services check every
/// request themselves.
bool kinolunePlusAllows(String feature) =>
    kinolunePlusActive && plusEntitlements.allows(feature);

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
/// Builds nothing without a backend for the build's payment mode. With one
/// but with selling stopped by the remote flag (SUB-035): the account row
/// (signing in on a new device or after a reinstall brings back what was
/// paid for) and, in store builds, "Restore purchases" — never a purchase
/// button, price or upsell badge. On sale: one card with two rows, the
/// cloud account (SUB-010) and the subscription (DSN-076) — in store builds
/// with the store's billing it opens the paywall (SUB-016); in full builds
/// with a signed-in account the site's checkout (ADR-0218). Full builds
/// never offer store purchases (ADR-0208).
class KinolunePlusAccountSlot extends StatelessWidget {
  const KinolunePlusAccountSlot({
    super.key,
    this.checkoutLink,
    this.invite = false,
    this.sign = 34,
  });

  /// How wide the signs of the list under it are ([AccountCard.sign]).
  final double sign;

  /// On a page that invites (the locked achievements, DSN-054): the button
  /// first and in the middle, the account under it in a panel.
  final bool invite;

  /// Issues the account-link token for the web checkout; defaults to
  /// [plusCheckoutLinkIssuer] (null until the cloud account sign-in).
  final CheckoutLinkIssuer? checkoutLink;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      plusAvailability,
      plusEntitlements,
      _accountOf(context),
    ]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    // SUB-035: on sale — the account and the purchase buttons. Sale stopped
    // by the remote kill-switch — still the account and restoring store
    // purchases: the flag never takes away what was paid for, also on a new
    // device or after signing out (ADR-0233; stores require restore).
    final selling = _launched;
    if (!selling && !kinolunePlusActive) return const SizedBox.shrink();
    final issuer = checkoutLink ?? plusCheckoutLinkIssuer;
    final billing = plusStoreBillingForPaywall();
    // BUG-498: a blocked account cannot use what it would pay for; its row
    // says that it is blocked.
    final buys = selling && _accountOf(context)?.account?.ban == null;
    final store = buys && billing != null;
    final site = buys && plusWebCheckoutAllowed && issuer != null;
    final restore = !selling && kinolunePlusPayments && billing != null;
    final l = context.l10n;
    final found = SettingsFound.shows(context, [
      restore ? l.plusPaywallRestore : plusOpenLabel(l),
    ]);
    return Padding(
      key: const ValueKey('kinolune-plus-account'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (invite) ...[
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                // store builds: IAP (SUB-016)
                if (store) const PlusStoreButton(lens: true),
                // full builds: site checkout
                if (site) _GetPlusButton(issuer: issuer, lens: true),
                if (restore) _RestorePlusButton(billing: billing),
              ],
            ),
            const SizedBox(height: 20),
            KPanel(
              borderRadius: BorderRadius.circular(
                KDensity.of(context).panelRadius,
              ),
              padding: const EdgeInsets.all(6),
              // BUG-496: a button of its own for a screen reader, without
              // the words that stand below it.
              child: Semantics(container: true, child: const AccountEntry()),
            ),
          ] else
            // The account itself is free: no badge on its row (DSN-054).
            AccountCard(
              sign: sign,
              more: !found
                  ? null
                  : store
                  ? _PlusRow(
                      key: const ValueKey('kinolune-plus-open'),
                      sign: sign,
                      onTap: () => openPlusPaywall(context, billing),
                    )
                  : site
                  ? _GetPlusButton(issuer: issuer, sign: sign)
                  : restore
                  ? _RestorePlusButton(billing: billing, sign: sign)
                  : null,
            ),
          // It is about the buttons that sell, not about the account, which
          // costs nothing.
          if ((store || site) && plusAvailability.sandbox)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                container: true,
                child: Text(
                  context.l10n.plusSandboxNote,
                  key: const ValueKey('kinolune-plus-sandbox'),
                  textAlign: invite ? TextAlign.center : TextAlign.start,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

AccountController? _accountOf(BuildContext context) {
  final store = Services.maybeOf(context)?.secureStore;
  return store == null ? null : sharedAccountController(store);
}

/// The subscription in the card of the account (DSN-076): what it gives, or
/// until when it works.
class _PlusRow extends StatelessWidget {
  const _PlusRow({
    super.key,
    required this.sign,
    required this.onTap,
    this.busy = false,
  });

  final double sign;
  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final account = _accountOf(context);
    return ListenableBuilder(
      listenable: Listenable.merge([account, plusEntitlements]),
      builder: (context, _) {
        final title = plusOpenLabel(context.l10n);
        final hint = _plusHint(context, account);
        return AccountCardRow(
          sign: sign,
          picture: (_) => const KinoluneLogo(size: 30, showName: false),
          title: title,
          hint: hint,
          onTap: onTap,
          busy: busy,
        );
      },
    );
  }
}

String _plusHint(BuildContext context, AccountController? account) {
  final l = context.l10n;
  if (!plusEntitlements.allows('remote_relay')) {
    return l.plusPaywallFeatureRemote;
  }
  final sub = account?.phase == AccountPhase.signedIn
      ? account!.subscription
      : null;
  if (sub?.status == SubscriptionStatus.grace) return l.accountPlanGrace;
  // The end of a grant of our backend is the end of its grace, not of what
  // was paid: that one the account knows.
  final grant = plusEntitlements.value;
  final until = sub != null && sub.status.entitles && sub.expiresAtMs != null
      ? DateTime.fromMillisecondsSinceEpoch(sub.expiresAtMs!)
      : grant.source == PlusGrantSource.store
      ? grant.until
      : null;
  if (until == null) return l.plusRowActive;
  final day = DateFormat.yMMMd(Localizations.localeOf(context).toString())
      .format(until.toLocal())
      .replaceAll(' ', '\u00a0');
  return l.plusPaywallActive(day);
}

/// The words of the button that opens the subscription: what it is of, and
/// for who has it only its name, since the page says until when.
String plusOpenLabel(AppLocalizations l) =>
    plusEntitlements.allows('remote_relay')
    ? kPlusName
    : l.plusCheckoutGet(kPlusName);

/// The button that sells Kinolune+ in this build, for a place outside
/// Settings (SUB-028): the store's paywall in store builds, the site's
/// checkout in full ones. Null while nothing is on sale or it cannot be
/// bought here.
Widget? plusBuyButton() {
  if (!_launched) return null;
  if (plusStoreBillingForPaywall() != null) return const PlusStoreButton();
  final issuer = plusCheckoutLinkIssuer;
  if (!plusWebCheckoutAllowed || issuer == null) return null;
  return _GetPlusButton(issuer: issuer);
}

/// "Restore purchases" while selling is stopped (store builds with the
/// store's billing only; nothing elsewhere). Restores through the same
/// account-bound billing as the paywall, so restored purchases are claimed
/// for the signed-in cloud account too.
class _RestorePlusButton extends StatefulWidget {
  const _RestorePlusButton({required this.billing, this.sign});

  final PurchaseBackend billing;

  /// In the card of the account: how wide its signs are. Null — a button.
  final double? sign;

  @override
  State<_RestorePlusButton> createState() => _RestorePlusButtonState();
}

class _RestorePlusButtonState extends State<_RestorePlusButton> {
  bool _busy = false;

  Future<void> _restore() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l = context.l10n;
    final c = plusController(accountBoundBilling(context, widget.billing));
    setState(() => _busy = true);
    try {
      await c.restore();
    } finally {
      c.dispose();
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final text = switch (c.notice) {
      PlusNotice.restored => l.plusPaywallRestored,
      PlusNotice.nothingToRestore => l.plusPaywallNothingToRestore,
      _ => l.plusPaywallErrorStore,
    };
    messenger?.showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    const key = ValueKey('kinolune-plus-restore');
    final label = context.l10n.plusPaywallRestore;
    if (widget.sign case final sign?) {
      return AccountCardRow(
        key: key,
        sign: sign,
        picture: (ink) =>
            Icon(Icons.restore, size: 26, color: ink ?? KColors.textPrimary),
        title: label,
        hint: '',
        onTap: _restore,
        busy: _busy,
      );
    }
    return KButton(key: key, onPressed: _busy ? null : _restore, label: label);
  }
}

/// "Get Kinolune+" (full builds): asks the backend for a link token and
/// opens the site's checkout in the browser.
class _GetPlusButton extends StatefulWidget {
  const _GetPlusButton({required this.issuer, this.lens = false, this.sign});

  final CheckoutLinkIssuer issuer;

  /// The one main action of its page.
  final bool lens;

  /// In the card of the account: how wide its signs are. Null — a button.
  final double? sign;

  @override
  State<_GetPlusButton> createState() => _GetPlusButtonState();
}

class _GetPlusButtonState extends State<_GetPlusButton> {
  bool _busy = false;

  Future<void> _open() async {
    // BUG-498: like the store's paywall, its page says why.
    if (_accountOf(context)?.account?.ban != null) return openAccount(context);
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
  Widget build(BuildContext context) {
    const key = ValueKey('kinolune-plus-get');
    if (widget.sign case final sign?) {
      return _PlusRow(
        key: key,
        sign: sign,
        busy: _busy,
        // Who has it already is shown it, not sold it again.
        onTap: plusEntitlements.allows('remote_relay')
            ? () => openAccount(context)
            : _open,
      );
    }
    return KButton(
      key: key,
      primary: !KDensity.of(context).isTv,
      lens: widget.lens,
      autofocus: widget.lens && KDensity.of(context).isTv,
      icon: widget.lens ? Icons.add_rounded : null,
      busy: _busy,
      onPressed: _busy ? null : _open,
      label: context.l10n.plusCheckoutGet(kPlusName),
    );
  }
}
