// SPDX-License-Identifier: MPL-2.0
//
// SUB-028: Kinolune+ from a gift code ends by itself: nobody is charged and
// no subscription starts. A week before and on the last day a card on Home
// says so and offers to subscribe, each once. Not to a subscriber (the
// backend names the end only when nothing bought runs), not to a child, and
// not where Kinolune+ is not on sale.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../account/account_backend.dart';
import '../account/account_controller.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../services/preferences.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_panel.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/thing_row.dart';
import 'plus_availability.dart';

/// The clock of the cards.
@visibleForTesting
DateTime Function() plusFreeEndClock = DateTime.now;

/// Which card is due.
enum PlusFreeEndStage {
  /// Ends within a week.
  soon,

  /// Ends today.
  today,

  /// Has ended.
  over,
}

/// How long before the end the first card comes.
const _before = Duration(days: 7);

/// How long after the end the app still says that it is over: who opens it
/// a month later has known for long.
const _after = Duration(days: 7);

/// The card due at [now] for free time that ends at [until].
@visibleForTesting
PlusFreeEndStage? plusFreeEndStage(DateTime until, DateTime now) {
  final end = until.toLocal();
  final here = now.toLocal();
  if (!here.isBefore(end)) {
    return here.difference(end) < _after ? PlusFreeEndStage.over : null;
  }
  if (!here.isBefore(DateTime(end.year, end.month, end.day))) {
    return PlusFreeEndStage.today;
  }
  return end.difference(here) <= _before ? PlusFreeEndStage.soon : null;
}

/// Whether [answer] (`Preferences.plusFreeEndAnswer`) was given to this card.
/// The last day is one occasion: after the card of today none comes to say
/// that it is over.
bool _answered(String? answer, int untilMs, PlusFreeEndStage stage) {
  final [end, was] = switch (answer?.split(' ')) {
    [final e, final w] => [e, w],
    _ => ['', ''],
  };
  if (end != '$untilMs') return false;
  return stage == PlusFreeEndStage.soon || was != PlusFreeEndStage.soon.name;
}

/// The card on Home.
class PlusFreeEndBanner extends StatefulWidget {
  const PlusFreeEndBanner({super.key, this.padTop = false});

  /// The card is the top of the page (an empty library).
  final bool padTop;

  @override
  State<PlusFreeEndBanner> createState() => _PlusFreeEndBannerState();
}

class _PlusFreeEndBannerState extends State<PlusFreeEndBanner> {
  AccountController? _account;
  Preferences? _preferences;
  String? _answer;

  /// Nothing is shown before the answer was read.
  bool _read = false;
  Timer? _timer;
  late final AppLifecycleListener _resumed;

  @override
  void initState() {
    super.initState();
    // The day changes while Home stays open, too.
    _timer = Timer.periodic(const Duration(hours: 1), (_) => _look());
    _resumed = AppLifecycleListener(onResume: _look);
  }

  void _look() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    if (_preferences == services.preferences) return;
    _preferences = services.preferences;
    // Asks nobody: a build without a backend has no account to look at.
    _account = kinolunePlusActive
        ? sharedAccountController(services.secureStore)
        : null;
    unawaited(_load(services.preferences));
  }

  Future<void> _load(Preferences preferences) async {
    final answer = await preferences.read(Preferences.plusFreeEndAnswer);
    if (!mounted) return;
    setState(() {
      _answer = answer;
      _read = true;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _resumed.dispose();
    super.dispose();
  }

  Future<void> _dismiss(int untilMs, PlusFreeEndStage stage) async {
    final answer = '$untilMs ${stage.name}';
    setState(() => _answer = answer);
    await _preferences?.write(Preferences.plusFreeEndAnswer, answer);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([plusAvailability, _account]),
    builder: (context, _) => _build(context) ?? const SizedBox.shrink(),
  );

  Widget? _build(BuildContext context) {
    final account = _account;
    if (!_read || account == null || account.phase != AccountPhase.signedIn) {
      return null;
    }
    final AccountSubscription(:freeUntilMs) = account.subscription;
    if (freeUntilMs == null || account.account?.ban != null) return null;
    final until = DateTime.fromMillisecondsSinceEpoch(freeUntilMs);
    final stage = plusFreeEndStage(until, plusFreeEndClock());
    if (stage == null || _answered(_answer, freeUntilMs, stage)) return null;
    final buy = plusBuyButton();
    if (buy == null) return null;

    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final date = DateFormat.MMMMd(Localizations.localeOf(context).toString())
        .format(until);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        widget.padTop ? d.safeTop(context) + (d.isPhone ? 48 : 0) : 8,
        d.pageInsets.right,
        8,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          key: ValueKey('home-plus-free-end-${stage.name}'),
          constraints: const BoxConstraints(maxWidth: 620),
          // Content of the page, not a thing over it: matte (DSN-053).
          child: KPanel(
            borderRadius: BorderRadius.circular(d.panelRadius),
            padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const ThingPicture(icon: Icons.event_rounded, size: 40),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(switch (stage) {
                        PlusFreeEndStage.soon => l.plusFreeEndSoon(date),
                        PlusFreeEndStage.today => l.plusFreeEndToday,
                        PlusFreeEndStage.over => l.plusFreeEndOver,
                      }, style: theme.titleMedium),
                      const SizedBox(height: 4),
                      Text(
                        stage == PlusFreeEndStage.over
                            ? l.plusFreeEndOverBody
                            : l.plusFreeEndBody,
                        style: theme.bodyMedium?.copyWith(
                          color: KColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          buy,
                          KButton(
                            key: const ValueKey('plus-free-end-later'),
                            label: l.plusFreeEndLater,
                            onPressed: () =>
                                unawaited(_dismiss(freeUntilMs, stage)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
