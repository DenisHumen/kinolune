// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: the Kinolune+ paywall of store builds. What the subscription
// gives, the plans with the store's own prices and the trial, «Восстановить
// покупки», links to the terms and the privacy policy, and the renewal
// terms the stores require (App Store Review Guideline 3.1.2, Play
// subscription policy). Only reachable when StorePayments allows store
// billing (ADR-0208) and Kinolune+ has launched (kinolune_plus.dart).

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_purchases/pa_purchases.dart';

import '../branding.dart';
import '../integration/player.dart' show PlayerBarSurface;
import '../l10n/l10n.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/kinolune_plus.dart';
import 'plus_purchase_controller.dart';

class PlusPaywall extends StatefulWidget {
  const PlusPaywall({super.key, required this.controller});

  /// Owned by the paywall: started on open, disposed on close.
  final PlusPurchaseController controller;

  @override
  State<PlusPaywall> createState() => _PlusPaywallState();
}

class _PlusPaywallState extends State<PlusPaywall> {
  PlusPurchaseController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(c.start());
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    return Scaffold(
      key: const ValueKey('plus-paywall'),
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        child: ListenableBuilder(
          listenable: c,
          builder: (context, _) => SingleChildScrollView(
            padding: d.pageInsets,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!d.isTv)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: IconButton(
                          tooltip: l.commonBack,
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: const BackButtonIcon(),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Center(
                      child: KinolunePlusName(
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                    const SizedBox(height: 20),
                    _Panel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 14,
                        children: [
                          for (final (icon, text) in [
                            (Icons.public, l.plusPaywallFeatureRemote),
                            (Icons.sync, l.plusPaywallFeatureSync),
                            (
                              Icons.notifications_active_outlined,
                              l.plusPaywallFeaturePush,
                            ),
                          ])
                            Row(
                              children: [
                                _Sign(icon),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Text(
                                    text,
                                    style: theme.textTheme.bodyLarge,
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l.plusPaywallFree,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 24),
                    ..._body(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context) {
    final l = context.l10n;
    switch (c.load) {
      case PlusLoad.loading:
        return const [
          Center(
            key: ValueKey('plus-paywall-loading'),
            child: CircularProgressIndicator(),
          ),
        ];
      case PlusLoad.failed:
        return [
          Text(
            '${l.plusPaywallLoadError} ${_errorText(l, c.error)}',
            key: const ValueKey('plus-paywall-load-error'),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const ValueKey('plus-paywall-retry'),
              onPressed: () => unawaited(c.start()),
              child: Text(l.plusPaywallRetry),
            ),
          ),
          ..._footer(context, purchasable: false),
        ];
      case PlusLoad.ready:
        break;
    }
    final active = c.status.active;
    return [
      if (active) _status(context),
      if (!active && c.plans.isEmpty)
        Text(
          l.plusPaywallNoPlans,
          key: const ValueKey('plus-paywall-no-plans'),
        ),
      if (!active)
        for (final (i, p) in c.plans.indexed) ...[
          if (i > 0) const SizedBox(height: 10),
          _PlanTile(plan: p, controller: c),
        ],
      if (!active && c.selected != null) ...[
        const SizedBox(height: 18),
        FilledButton(
          key: const ValueKey('plus-paywall-buy'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            shape: const StadiumBorder(),
          ),
          onPressed: c.busy ? null : () => unawaited(c.buy()),
          child: c.busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  c.selected!.freeTrial != null
                      ? l.plusPaywallStartTrial
                      : l.plusPaywallSubscribe,
                ),
        ),
      ],
      if (c.notice case final n?) ...[
        const SizedBox(height: 8),
        Text(
          _noticeText(l, n, c.error),
          key: const ValueKey('plus-paywall-notice'),
          textAlign: TextAlign.center,
        ),
      ],
      ..._footer(context, purchasable: !active && c.selected != null),
    ];
  }

  Widget _status(BuildContext context) {
    final l = context.l10n;
    final until = c.status.expiresAt;
    final date = until == null
        ? ''
        : DateFormat.yMMMd(Localizations.localeOf(context).toString())
              .format(until.toLocal());
    return _Panel(
      key: const ValueKey('plus-paywall-status'),
      child: Row(
        children: [
          const _Sign(Icons.check_rounded),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              c.status.inTrial
                  ? l.plusPaywallActiveTrial(date)
                  : l.plusPaywallActive(date),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _footer(BuildContext context, {required bool purchasable}) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final legal = switch (c.backend.store) {
      BillingStore.playStore => l.plusPaywallLegalPlayStore,
      BillingStore.appStore || BillingStore.test => l.plusPaywallLegalAppStore,
    };
    return [
      const SizedBox(height: 8),
      TextButton(
        key: const ValueKey('plus-paywall-restore'),
        onPressed: c.busy ? null : () => unawaited(c.restore()),
        child: Text(l.plusPaywallRestore),
      ),
      if (purchasable) ...[
        const SizedBox(height: 8),
        Text(
          c.selected?.freeTrial != null
              ? '$legal ${l.plusPaywallLegalTrial}'
              : legal,
          key: const ValueKey('plus-paywall-legal'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: KColors.textSecondary,
          ),
        ),
      ],
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          TextButton(
            key: const ValueKey('plus-paywall-terms'),
            onPressed: () =>
                unawaited(openExternalLink(Uri.parse(kPlusTermsUrl))),
            child: Text(l.plusPaywallTerms),
          ),
          TextButton(
            key: const ValueKey('plus-paywall-privacy'),
            onPressed: () =>
                unawaited(openExternalLink(Uri.parse(kPrivacyPolicyUrl))),
            child: Text(l.plusPaywallPrivacy),
          ),
        ],
      ),
    ];
  }
}

/// The dark rounded panel of the player's bar (DSN-047).
class _Panel extends StatelessWidget {
  const _Panel({super.key, required this.child});

  final Widget child;

  static const double radius = 24;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned.fill(child: PlayerBarSurface(radius: radius)),
      Padding(padding: const EdgeInsets.all(18), child: child),
    ],
  );
}

/// A sign in a quiet circle.
class _Sign extends StatelessWidget {
  const _Sign(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: KColors.overlay(.1),
    ),
    child: Icon(icon, size: 21, color: KColors.textPrimary),
  );
}

/// A plan with the store's price. Both stay in sight, so the prices can be
/// compared; the chosen one has a bright edge and a tick.
class _PlanTile extends StatelessWidget {
  const _PlanTile({required this.plan, required this.controller});

  final PlusPlan plan;
  final PlusPurchaseController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final selected = controller.selected == plan;
    final price = switch (plan.period) {
      PlanPeriod.monthly => l.plusPaywallPerMonth(plan.price),
      PlanPeriod.annual => l.plusPaywallPerYear(plan.price),
    };
    final name = plan.period == PlanPeriod.monthly
        ? l.plusPaywallMonthly
        : l.plusPaywallAnnual;
    final trial = plan.freeTrial;
    final terms = trial == null
        ? price
        : l.plusPaywallTrialThen(_trialText(l, trial), price);
    final still = MediaQuery.disableAnimationsOf(context);
    return KFocusable(
      key: ValueKey('plus-paywall-plan-${plan.period.name}'),
      selected: selected,
      // The remote starts at the chosen plan.
      autofocus: selected && KDensity.of(context).isTv,
      semanticLabel: '$name, $terms',
      radius: _Panel.radius,
      shadow: false,
      focusScale: 1.02,
      onActivate: controller.busy ? null : () => controller.select(plan),
      builder: (context, _) => AnimatedContainer(
        duration: still ? Duration.zero : const Duration(milliseconds: 180),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(_Panel.radius),
          border: Border.all(
            color: selected ? KColors.accent : Colors.transparent,
            width: 2,
          ),
        ),
        child: _Panel(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: theme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      terms,
                      style: theme.bodyMedium?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Icon(
                selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                color: selected ? KColors.accent : KColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _trialText(AppLocalizations l, FreeTrial t) => switch (t.unit) {
  TrialUnit.day => l.plusPaywallTrialDays(t.count),
  TrialUnit.week => l.plusPaywallTrialWeeks(t.count),
  TrialUnit.month => l.plusPaywallTrialMonths(t.count),
  TrialUnit.year => l.plusPaywallTrialYears(t.count),
};

String _errorText(AppLocalizations l, PurchaseErrorKind? e) => switch (e) {
  PurchaseErrorKind.network => l.plusPaywallErrorNetwork,
  PurchaseErrorKind.storeProblem => l.plusPaywallErrorStore,
  PurchaseErrorKind.notAllowed => l.plusPaywallErrorNotAllowed,
  PurchaseErrorKind.productUnavailable => l.plusPaywallErrorUnavailable,
  PurchaseErrorKind.alreadyOwned => l.plusPaywallErrorAlreadyOwned,
  PurchaseErrorKind.unknown || null => l.plusPaywallErrorUnknown,
};

String _noticeText(AppLocalizations l, PlusNotice n, PurchaseErrorKind? e) =>
    switch (n) {
      PlusNotice.purchased => l.plusPaywallPurchased,
      PlusNotice.restored => l.plusPaywallRestored,
      PlusNotice.nothingToRestore => l.plusPaywallNothingToRestore,
      PlusNotice.pending => l.plusPaywallPending,
      PlusNotice.error => _errorText(l, e),
    };
