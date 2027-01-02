// SPDX-License-Identifier: MPL-2.0
//
// SUB-016: the Kinolune+ paywall of store builds. What the subscription
// gives, the plans with the store's own prices and the trial, «Восстановить
// покупки», links to the terms and the privacy policy, and the renewal
// terms the stores require (App Store Review Guideline 3.1.2, Play
// subscription policy). Only reachable when StorePayments allows store
// billing (ADR-0208) and Kinolune+ has launched (kinolune_plus.dart).

import 'dart:async';
import 'dart:math' as math;

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaMoonRing, PaMotion, PaSpectralEdge;
import 'package:pa_purchases/pa_purchases.dart';

import '../account/account_backend.dart' show AccountSubscription;
import '../account/account_controller.dart';
import '../branding.dart';
import '../l10n/l10n.dart';
import '../screens/detail_sections.dart' show heroTitleStyle;
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart';
import '../widgets/k_panel.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/moon.dart';
import '../widgets/sliding_lens.dart' show KLens;
import 'plus_purchase_controller.dart';

class PlusPaywall extends StatefulWidget {
  const PlusPaywall({
    super.key,
    required this.controller,
    this.account,
    this.onSignIn,
  });

  /// Owned by the paywall: started on open, disposed on close.
  final PlusPurchaseController controller;

  /// Everything the subscription gives lives on our servers, so it works for
  /// an account. It can be bought without one (App Review 5.1.1); then the
  /// page asks to sign in. Null: a build without accounts.
  final AccountController? account;

  /// Opens the sign-in.
  final VoidCallback? onSignIn;

  @override
  State<PlusPaywall> createState() => _PlusPaywallState();
}

class _PlusPaywallState extends State<PlusPaywall> {
  PlusPurchaseController get c => widget.controller;

  late final AppLifecycleListener _resumed;
  Timer? _end;
  DateTime? _until;

  bool get _unsigned =>
      widget.onSignIn != null &&
      widget.account != null &&
      widget.account!.phase != AccountPhase.signedIn;

  /// This store sold it while the page was open: the account may still have
  /// what was refunded or ended a moment ago.
  bool _soldHere = false;

  /// The subscription the account has from another store or from the site:
  /// buying here would charge for the same thing twice. A free one (a gift)
  /// ends, so it can be bought.
  AccountSubscription? get _elsewhere {
    final account = widget.account;
    if (account == null ||
        _soldHere ||
        account.phase != AccountPhase.signedIn) {
      return null;
    }
    final s = account.subscription;
    if (!s.status.entitles || s.freeUntilMs != null) return null;
    final until = s.expiresAtMs;
    if (until != null && until <= DateTime.now().millisecondsSinceEpoch) {
      return null;
    }
    return s;
  }

  /// BUG-720: a free one runs out, so it can be bought, but who has it is
  /// told first that it is there and until when.
  DateTime? get _freeUntil {
    final account = widget.account;
    if (account == null || account.phase != AccountPhase.signedIn) return null;
    final s = account.subscription;
    final until = s.freeUntilMs;
    if (!s.status.entitles || until == null) return null;
    final at = DateTime.fromMillisecondsSinceEpoch(until);
    return at.isAfter(DateTime.now()) ? at : null;
  }

  /// The store's subscription did not reach this account (BUG-732).
  bool get _notLinked =>
      c.status.active && (widget.account?.purchaseNotLinked ?? false);

  @override
  void initState() {
    super.initState();
    _resumed = AppLifecycleListener(onResume: () => unawaited(c.refresh()));
    c.addListener(_watchEnd);
    unawaited(c.start());
    // Bought on another device a minute ago: known before selling.
    // After the frame: the page under this one listens to the account.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final a = mounted ? widget.account : null;
      if (a?.phase == AccountPhase.signedIn) unawaited(a!.refresh());
    });
  }

  /// The page can stay open when the period ends.
  void _watchEnd() {
    if (c.status.active) _soldHere = true;
    final until = c.status.active ? c.status.expiresAt : null;
    if (until == _until) return;
    _until = until;
    _end?.cancel();
    if (until == null) return;
    // A second later: the store's clock decides, not this one.
    final left = until.difference(DateTime.now()) + const Duration(seconds: 1);
    if (left.isNegative) return;
    _end = Timer(left, () => unawaited(_askAtEnd(until)));
  }

  /// Seconds after the end the store may still call the subscription active:
  /// asks again for a minute, unless it is over or renewed.
  Future<void> _askAtEnd(DateTime until, [int asked = 1]) async {
    await c.refresh();
    if (!mounted || asked >= 6) return;
    if (!c.status.active || c.status.expiresAt != until) return;
    _end = Timer(
      const Duration(seconds: 10),
      () => unawaited(_askAtEnd(until, asked + 1)),
    );
  }

  @override
  void dispose() {
    _end?.cancel();
    _resumed.dispose();
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    return Scaffold(
      key: const ValueKey('plus-paywall'),
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        child: Stack(
          children: [
            ListenableBuilder(
              listenable: Listenable.merge([c, widget.account]),
              builder: (context, _) => LayoutBuilder(
                builder: (context, box) => SingleChildScrollView(
                  padding: d.pageInsets,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(
                        0,
                        box.maxHeight - d.pageInsets.vertical,
                      ),
                    ),
                    child: Center(
                      child: box.maxWidth >= 840
                          ? _wide()
                          : _narrow(box.maxHeight),
                    ),
                  ),
                ),
              ),
            ),
            // The way back is in sight on a TV too, as on every page.
            Positioned(
              top: d.isTv ? 20 : 8,
              left: d.isTv
                  ? d.pageInsets.left - 12
                  : 8 + MediaQuery.paddingOf(context).left,
              child: IconButton(
                tooltip: l.commonBack,
                // The page scrolls under it.
                style: IconButton.styleFrom(
                  foregroundColor: KColors.textPrimary,
                  backgroundColor: Theme.of(context).scaffoldBackgroundColor
                      .withValues(alpha: .8),
                ),
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const BackButtonIcon(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// What it is on the left, what it costs on the right (DSN-054).
  Widget _wide() => Builder(
    builder: (context) {
      final d = KDensity.of(context);
      final moon = d.isTv ? 150.0 : 260.0;
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1080),
        child: Row(
          children: [
            Expanded(
              flex: 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Transform.translate(
                    offset: Offset(-moon * .08, 0),
                    child: MoonLamp(size: moon, rise: true),
                  ),
                  SizedBox(height: d.isTv ? 4 : 16),
                  const _PlusName(centred: false),
                  SizedBox(height: d.isTv ? 16 : 28),
                  const _Benefits(),
                ],
              ),
            ),
            SizedBox(width: d.isTv ? 36 : 72),
            Expanded(
              flex: 11,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _body(context),
              ),
            ),
          ],
        ),
      );
    },
  );

  /// What the words, the prices and the button take of a phone's screen.
  static const _narrowWords = 612.0;

  Widget _narrow(double height) => Builder(
    builder: (context) {
      // The moon takes what they leave: the price and the button are in
      // sight at once (PKG-013). On the smallest phone nothing is left, and
      // what it gives goes under the button (BUG-456).
      final moon = math.min(240.0, height - _narrowWords);
      final roomy = moon >= 72;
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (roomy) Center(child: MoonLamp(size: moon, rise: true)),
            const _PlusName(centred: true),
            SizedBox(height: roomy ? 26 : 18),
            if (roomy) ...[const _Benefits(), const SizedBox(height: 28)],
            ..._body(context, tight: !roomy),
          ],
        ),
      );
    },
  );

  /// [tight]: what the subscription gives stands under the button.
  List<Widget> _body(BuildContext context, {bool tight = false}) {
    final l = context.l10n;
    switch (c.load) {
      case PlusLoad.loading:
        return const [
          Center(
            key: ValueKey('plus-paywall-loading'),
            child: SizedBox.square(
              dimension: 44,
              child: PaMoonRing(busy: true),
            ),
          ),
        ];
      case PlusLoad.failed:
        if (_elsewhere case final s?) return _hasIt(context, s, tight: tight);
        return [
          Text(
            switch (c.error) {
              // Nothing was bought here: no words of a purchase.
              null || PurchaseErrorKind.unknown => l.plusPaywallLoadError,
              final e => '${l.plusPaywallLoadError} ${_errorText(l, e)}',
            },
            key: const ValueKey('plus-paywall-load-error'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          ..._retry(context),
          if (tight) ...const [SizedBox(height: 24), _Benefits()],
          ..._footer(context, purchasable: false),
        ];
      case PlusLoad.ready:
        break;
    }
    final active = c.status.active;
    if (_elsewhere case final s? when !active) {
      return _hasIt(context, s, tight: tight);
    }
    return [
      if (active)
        _status(context)
      else if (_freeUntil case final until?) ...[
        _panel(context, l.plusPaywallActive(_day(context, until))),
        const SizedBox(height: 18),
      ],
      if (_notLinked) ...[
        const SizedBox(height: 18),
        Text(
          l.accountPurchaseNotLinked,
          key: const ValueKey('plus-paywall-not-linked'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ],
      if (active && _unsigned) ...[
        const SizedBox(height: 18),
        Text(
          l.plusPaywallSignInWhy,
          key: const ValueKey('plus-paywall-sign-in-why'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 14),
        KButton(
          key: const ValueKey('plus-paywall-sign-in'),
          lens: true,
          expand: true,
          autofocus: KDensity.of(context).isTv,
          icon: Icons.login_rounded,
          label: l.plusPaywallSignIn,
          onPressed: widget.onSignIn,
        ),
      ],
      // The App Store gives an empty list for a region and for a fault alike.
      if (!active && c.plans.isEmpty) ...[
        Text(
          l.plusPaywallNoPlans,
          key: const ValueKey('plus-paywall-no-plans'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        ..._retry(context),
      ],
      if (!active && c.plans.isNotEmpty) _PlanSwitch(controller: c),
      if (!active && c.selected != null) ...[
        const SizedBox(height: 16),
        KButton(
          key: const ValueKey('plus-paywall-buy'),
          lens: true,
          expand: true,
          busy: c.busy,
          icon: Icons.add_rounded,
          label: c.selected!.freeTrial != null
              ? l.plusPaywallStartTrial
              : l.plusPaywallSubscribe,
          onPressed: c.busy ? null : () => unawaited(c.buy()),
        ),
      ],
      if (c.notice case final n?
          when !_notLinked ||
              (n != PlusNotice.restored && n != PlusNotice.purchased)) ...[
        const SizedBox(height: 8),
        Text(
          _noticeText(l, n, c.error),
          key: const ValueKey('plus-paywall-notice'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ],
      if (tight) ...const [SizedBox(height: 24), _Benefits()],
      ..._footer(context, purchasable: !active && c.selected != null),
    ];
  }

  List<Widget> _retry(BuildContext context) => [
    const SizedBox(height: 18),
    KButton(
      key: const ValueKey('plus-paywall-retry'),
      autofocus: KDensity.of(context).isTv,
      lens: true,
      expand: true,
      icon: Icons.refresh_rounded,
      onPressed: () => unawaited(c.start()),
      label: context.l10n.plusPaywallRetry,
    ),
  ];

  List<Widget> _hasIt(
    BuildContext context,
    AccountSubscription s, {
    required bool tight,
  }) {
    final l = context.l10n;
    return [
      _panel(context, switch (s.expiresAtMs) {
        null => l.accountPlanActive,
        final ms => l.accountPlanEnds(
          _day(context, DateTime.fromMillisecondsSinceEpoch(ms)),
        ),
      }),
      const SizedBox(height: 14),
      Text(
        l.plusPaywallElsewhere,
        key: const ValueKey('plus-paywall-elsewhere'),
        style: Theme.of(context).textTheme.bodyLarge,
      ),
      if (tight) ...const [SizedBox(height: 24), _Benefits()],
      ..._footer(context, purchasable: false),
    ];
  }

  String _day(BuildContext context, DateTime at) =>
      DateFormat.yMMMd(Localizations.localeOf(context).toString())
          .format(at.toLocal())
          // «31 груд. 2026 р.» stays on one line.
          .replaceAll(' ', '\u00a0');

  Widget _status(BuildContext context) {
    final l = context.l10n;
    final until = c.status.expiresAt;
    final date = until == null ? '' : _day(context, until);
    return _panel(
      context,
      c.status.willRenew == false && until != null
          ? l.plusPaywallCancelled(date)
          : c.status.inTrial
          ? l.plusPaywallActiveTrial(date)
          : l.plusPaywallActive(date),
    );
  }

  Widget _panel(BuildContext context, String text) {
    return KPanel(
      key: const ValueKey('plus-paywall-status'),
      borderRadius: BorderRadius.circular(24),
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          const _Sign(Icons.check_rounded),
          const SizedBox(width: 14),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.titleMedium),
          ),
        ],
      ),
    );
  }

  /// Over the app where the store can (SUB-049), else its page.
  Future<void> _manage() async {
    if (await c.manage()) return;
    await _openSubscriptions(c.backend.store);
  }

  List<Widget> _footer(BuildContext context, {required bool purchasable}) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final legal = switch (c.backend.store) {
      BillingStore.playStore => l.plusPaywallLegalPlayStore,
      BillingStore.appStore || BillingStore.test => l.plusPaywallLegalAppStore,
    };
    // Read by those who are about to pay: as large as other text and not
    // folded away (App Store Review Guideline 3.1.2).
    return [
      if (purchasable) ...[
        const SizedBox(height: 16),
        Text(
          c.selected?.freeTrial != null
              ? '$legal ${l.plusPaywallLegalTrial}'
              : legal,
          key: const ValueKey('plus-paywall-legal'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: KColors.textSecondary,
            height: 1.45,
          ),
        ),
      ],
      const SizedBox(height: 16),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilterPill(
            key: const ValueKey('plus-paywall-restore'),
            selected: false,
            onTap: c.busy ? null : () => unawaited(c.restore()),
            label: l.plusPaywallRestore,
          ),
          // Where it is cancelled: only the store can do that.
          if (c.status.active)
            FilterPill(
              key: const ValueKey('plus-paywall-manage'),
              selected: false,
              onTap: () => unawaited(_manage()),
              label: l.plusPaywallManage,
            ),
          FilterPill(
            key: const ValueKey('plus-paywall-terms'),
            selected: false,
            onTap: () =>
                unawaited(openExternalLink(plusTermsUrl(l.localeName))),
            label: l.plusPaywallTerms,
          ),
          FilterPill(
            key: const ValueKey('plus-paywall-privacy'),
            selected: false,
            onTap: () =>
                unawaited(openExternalLink(privacyPolicyUrl(l.localeName))),
            label: l.plusPaywallPrivacy,
          ),
        ],
      ),
    ];
  }
}

/// Where the subscription is cancelled, when no paywall is open: the store's
/// own window over the app where there is one, else its page.
Future<void> manageStoreSubscription(PurchaseBackend billing) async {
  if (billing is ManagedSubscription &&
      await (billing as ManagedSubscription).manage()) {
    return;
  }
  await _openSubscriptions(billing.store);
}

Future<void> _openSubscriptions(BillingStore store) =>
    openExternalLink(switch (store) {
      BillingStore.playStore => _playSubscriptions,
      BillingStore.appStore || BillingStore.test => _appStoreSubscriptions,
    });

final _appStoreSubscriptions = Uri.https(
  'apps.apple.com',
  '/account/subscriptions',
);
final _playSubscriptions = Uri.https(
  'play.google.com',
  '/store/account/subscriptions',
);

/// The name, and the one sentence that matters: what is free stays free.
class _PlusName extends StatelessWidget {
  const _PlusName({required this.centred});

  final bool centred;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: centred
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        // Large text must not run under the way back beside it (BUG-480).
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: centred ? 44 : 0),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: KinolunePlusName(style: heroTitleStyle(context, scale: .86)),
          ),
        ),
      ),
      const SizedBox(height: 8),
      Text(
        context.l10n.plusPaywallFree,
        textAlign: centred ? TextAlign.center : TextAlign.start,
        style: Theme.of(context).textTheme.bodyLarge
            ?.copyWith(color: KColors.textSecondary),
      ),
    ],
  );
}

/// What the subscription gives, each with its sign on a disc of glass.
class _Benefits extends StatelessWidget {
  const _Benefits();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tv = KDensity.of(context).isTv;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tv ? 10 : 14,
      children: [
        // With what it needs and what it does not do (PKG-013): who pays must
        // not be surprised after it.
        for (final (icon, text, how) in [
          (
            Icons.public,
            l.plusPaywallFeatureRemote,
            l.plusPaywallFeatureRemoteHow,
          ),
          (
            Icons.cloud_sync_outlined,
            l.plusPaywallFeatureSync,
            l.plusPaywallFeatureSyncHow,
          ),
          (
            Icons.notifications_active_outlined,
            l.plusPaywallFeaturePush,
            l.plusPaywallFeaturePushHow,
          ),
        ])
          Row(
            children: [
              _Sign(icon),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(text, style: Theme.of(context).textTheme.titleMedium),
                    Text(
                      how,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: KColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// A sign on a disc of dark glass.
class _Sign extends StatelessWidget {
  const _Sign(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: PaSpectralEdge(
      radius: 24,
      child: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [KColors.overlay(.12), KColors.overlay(.03)],
          ),
        ),
        child: Icon(icon, size: 23, color: KColors.textPrimary),
      ),
    ),
  );
}

/// The plans as one switch (DSN-054): both with the store's own price in
/// sight, so they can be compared; the lens lies under the chosen one.
class _PlanSwitch extends StatelessWidget {
  const _PlanSwitch({required this.controller});

  final PlusPurchaseController controller;

  static const _radius = 24.0, _gap = 4.0;

  @override
  Widget build(BuildContext context) {
    final plans = controller.plans;
    final at = plans.indexWhere((p) => p == controller.selected);
    return MatteSurface(
      borderRadius: BorderRadius.circular(_radius),
      child: Padding(
        padding: const EdgeInsets.all(_gap),
        child: IntrinsicHeight(
          child: Stack(
            children: [
              if (at >= 0 && plans.length > 1)
                Positioned.fill(
                  child: AnimatedAlign(
                    duration: PaMotion.of(context).normal,
                    curve: Curves.easeOutCubic,
                    alignment: AlignmentDirectional(
                      -1 + 2 * at / (plans.length - 1),
                      0,
                    ),
                    child: FractionallySizedBox(
                      widthFactor: 1 / plans.length,
                      heightFactor: 1,
                      child: const KLens(radius: _radius - _gap),
                    ),
                  ),
                )
              else if (at >= 0)
                const Positioned.fill(child: KLens(radius: _radius - _gap)),
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final p in plans)
                    Expanded(
                      child: _PlanTile(plan: p, controller: controller),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlanTile extends StatelessWidget {
  const _PlanTile({required this.plan, required this.controller});

  final PlusPlan plan;
  final PlusPurchaseController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final d = KDensity.of(context);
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
    return KFocusable(
      key: ValueKey('plus-paywall-plan-${plan.period.name}'),
      selected: selected,
      // The remote starts at the chosen plan.
      autofocus: selected && d.isTv,
      semanticLabel: '$name, $terms',
      radius: _PlanSwitch._radius - _PlanSwitch._gap,
      shadow: false,
      light: false,
      frame: !d.isTv,
      focusScale: 1,
      onActivate: controller.busy ? null : () => controller.select(plan),
      builder: (context, focused) {
        // On a TV the plaque is the focus, as in every list (DSN-053).
        final plaque = focused && d.isTv;
        final ink = plaque ? KColors.focusLabel : KColors.textPrimary;
        return ExcludeSemantics(
          child: AnimatedContainer(
            duration: PaMotion.of(context).fast,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            decoration: BoxDecoration(
              color: plaque ? KColors.focusFill : KColors.overlay(0),
              borderRadius: BorderRadius.circular(
                _PlanSwitch._radius - _PlanSwitch._gap,
              ),
            ),
            child: Column(
              // Names, prices and trials of both plans on the same lines.
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // The choice is told by a sign too, not by light alone.
                    if (selected) ...[
                      Icon(Icons.check_rounded, size: 18, color: ink),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        name,
                        textAlign: TextAlign.center,
                        style: theme.titleMedium?.copyWith(color: ink),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                // The price is one piece with its period and never broken.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    price.replaceAll(' ', '\u00A0'),
                    maxLines: 1,
                    style: theme.titleLarge?.copyWith(color: ink),
                  ),
                ),
                if (trial != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    l.plusPaywallTrialFree(_trialText(l, trial)),
                    textAlign: TextAlign.center,
                    style: theme.bodySmall?.copyWith(
                      color: plaque ? ink : KColors.textPrimary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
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
