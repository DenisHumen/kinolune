// SPDX-License-Identifier: MPL-2.0
//
// SRV-029 (ADR-0262): somebody away from home pressed «Смотреть» or opened a
// folder of the own server, and no way leads there. The window says what is
// true in this state (away_access.dart) and what can be done now; it comes
// only as an answer to that press, never by itself, never at home and never
// in a kid's profile. What is sold and how is decided by `Entitlements`,
// `PlusAvailability` and `StorePayments`, not here.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../account/account_entry.dart' show openAccount;
import '../billing/plus_checkout.dart' show plusWebCheckoutAllowed;
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../plus/plus_store_button.dart' show plusStoreBillingForPaywall;
import '../services/app_services.dart';
import '../sources/availability.dart';
import '../sources/away_access.dart';
import '../sources/remote_access.dart';
import '../sources/source_manager.dart';
import '../store_payments.dart';
import '../sync/device_sync.dart' show SyncDeviceKind;
import '../theme/kinolune_theme.dart';
import '../widgets/device_art.dart';
import '../widgets/form_window.dart';
import '../widgets/kinolune_plus.dart';
import 'server_remote_section.dart' show plusRelayRuns;

/// The own server the file of [item] lies on; null for anything else.
ManagedSource? ownServerOf(AppServices services, LibraryItem item) => services
    .managedSources
    .where(
      (m) =>
          m.type == SourceType.kinolune &&
          item.filePath.startsWith('${m.address}/'),
    )
    .firstOrNull;

/// Whether to go on with what the person asked of [server]. False only when
/// they are surely away, no way answered and the window told them so;
/// «Повторить» in it asks again. [busy] runs before a question that takes a
/// while, [answered] before the window comes, [off] when the server is at home
/// and does not answer: it is switched off, going on leads nowhere (BUG-760).
Future<bool> reachOwnServer(
  BuildContext context,
  ManagedSource? server, {
  VoidCallback? busy,
  VoidCallback? answered,
  VoidCallback? off,
}) async {
  final services = Services.read(context);
  final link = services.remoteAccess;
  if (server == null ||
      server.type != SourceType.kinolune ||
      link == null ||
      services.profileControl.restricted) {
    if (server != null &&
        services.availability.ofSource(server.id)?.status ==
            Availability.unavailable) {
      off?.call();
    }
    return true;
  }
  final availability = services.availability;
  while (true) {
    final status = availability.ofSource(server.id)?.status;
    switch (status) {
      case Availability.unavailable || Availability.unknown:
        break;
      // It answers, is not watched, or something else is the matter.
      case _:
        return true;
    }
    final away = surelyAway(
      network: await deviceNetwork(),
      address: server.address,
      familySeen: availability.targets.any((t) => t.isPeer && t.status.isUp),
      home: await services.homeMemory.networks(server.id),
    );
    // It was silent at home already: it is switched off, and nothing here
    // would wake it.
    if (!away || await services.homeMemory.silentAtHome(server.id)) {
      if (status == Availability.unavailable) off?.call();
      return true;
    }
    busy?.call();
    final RemoteAccessState state;
    try {
      state = await link.check(server.id);
    } catch (e) {
      debugPrint('Way to ${server.id} not checked: $e');
      return true;
    }
    if (state.route != null) {
      availability.retry('source:${server.id}');
      return true;
    }
    if (!context.mounted) return false;
    final offer = awayOffer(
      state: state,
      supervised: services.profileControl.restricted,
      backend: kinolunePlusActive,
      subscribed: kinolunePlusAllows('remote_relay'),
      relayRuns: plusRelayRuns,
      store: !StorePayments.externalPaymentLinks,
      selling:
          kinolunePlusLaunched &&
          (plusWebCheckoutAllowed || plusStoreBillingForPaywall() != null),
    );
    if (offer == AwayOffer.none) return true;
    answered?.call();
    final again = await showKForm<bool>(
      context: context,
      maxWidth: 480,
      builder: (_) => AwayOfferWindow(
        offer: offer,
        full: state.problem == RemoteProblem.relayFull,
      ),
    );
    if (again != true || !context.mounted) return false;
  }
}

/// What the app says away from home; pops true for «Повторить».
class AwayOfferWindow extends StatelessWidget {
  const AwayOfferWindow({super.key, required this.offer, this.full = false});

  final AwayOffer offer;

  /// [AwayOffer.usedUp]: by all subscribers together.
  final bool full;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final body = switch (offer) {
      AwayOffer.openAtHome => l.serverRemoteProblemWaiting,
      AwayOffer.relayNotReady => l.serverRemoteProblemNotReady,
      AwayOffer.usedUp => relayReasonText(
        l,
        full ? RelayRefusalReason.full : RelayRefusalReason.limitReached,
      ),
      AwayOffer.soon => l.serverAwaySoon,
      AwayOffer.gift || AwayOffer.buy => l.serverAwayOffer,
      AwayOffer.neutral => l.serverAwayNeutral,
      AwayOffer.none => l.serverManageStatusAwayHint,
    };
    final offers = offer == AwayOffer.gift || offer == AwayOffer.buy;
    // Through our servers: what they see is said beside it.
    final ours = offers || offer == AwayOffer.soon;
    final retry =
        offer == AwayOffer.openAtHome ||
        offer == AwayOffer.relayNotReady ||
        offer == AwayOffer.usedUp ||
        offer == AwayOffer.none;
    final height = d.isTv ? 84.0 : 76.0;
    return FormWindow(
      key: ValueKey('away-offer-${offer.name}'),
      title: offer == AwayOffer.none
          ? l.serverManageStatusAway
          : l.serverAwayTitle,
      closes: retry || offers,
      cancelKey: const ValueKey('away-close'),
      cancelLabel: l.commonDismiss,
      main: retry
          ? FormAction(
              key: const ValueKey('away-retry'),
              icon: Icons.refresh_rounded,
              label: l.commonScreenErrorRetry,
              onPressed: () => Navigator.pop(context, true),
            )
          : offer == AwayOffer.gift
          ? FormAction(
              key: const ValueKey('away-gift'),
              icon: Icons.redeem_outlined,
              label: l.serverAwayGift,
              onPressed: () {
                final page = Navigator.of(context, rootNavigator: true).context;
                Navigator.pop(context);
                openAccount(page);
              },
            )
          : offer == AwayOffer.buy
          ? null
          : FormAction(
              key: const ValueKey('away-ok'),
              icon: Icons.check_rounded,
              label: l.libraryUnplayableOk,
              onPressed: () => Navigator.pop(context),
            ),
      children: [
        ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 18),
            child: Center(
              child: DevicePath(
                maxWidth: 340,
                from: DeviceArt(kind: thisDeviceKind(context), height: height),
                to: DeviceArt(kind: SyncDeviceKind.server, height: height),
                state: PathState.broken,
              ),
            ),
          ),
        ),
        Text(
          body,
          key: const ValueKey('away-body'),
          style: theme.bodyLarge?.copyWith(color: KColors.textPrimary),
        ),
        const SizedBox(height: 12),
        if (offers) FormNote(l.serverAwayOnceHome, gap: 10),
        if (offer == AwayOffer.gift) FormNote(l.serverAwaySalesSoon, gap: 10),
        if (offer == AwayOffer.buy) ...[
          const SizedBox(height: 4),
          const KinolunePlusAccountSlot(invite: true),
          const SizedBox(height: 10),
        ],
        if (ours)
          Text(
            l.serverRemotePrivacy,
            key: const ValueKey('away-privacy'),
            style: theme.bodySmall?.copyWith(color: KColors.textSecondary),
          ),
        const SizedBox(height: 4),
      ],
    );
  }
}
