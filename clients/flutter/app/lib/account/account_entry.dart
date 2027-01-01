// SPDX-License-Identifier: MPL-2.0
//
// The way to the account (DSN-054): a card at the top of Settings, which is
// what the picture of the person on Home opens, and a quiet row on the last
// page of the first run. Signed in, both say who.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../l10n/l10n.dart';
import '../plus/plus_paywall.dart' show manageStoreSubscription;
import '../plus/plus_store_button.dart'
    show openPlusPaywall, plusStoreBillingForPaywall;
import '../profiles/profile_avatar.dart';
import '../services/app_services.dart';
import '../sync/cloud_sync_controller.dart';
import '../sync/find_devices.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_panel.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/whole_words.dart';
import 'account_backend.dart' show AccountProvider;
import 'account_controller.dart';
import 'account_photo.dart';
import 'account_screen.dart';

/// Whether this build has accounts at all.
bool get accountOffered => kinolunePlusLaunched || kinolunePlusActive;

/// [onWatch], [onAlone]: see [AccountScreen], [start]: [AccountScreen.start].
void openAccount(
  BuildContext context, {
  VoidCallback? onWatch,
  VoidCallback? onAlone,
  AccountProvider? start,
}) {
  final services = Services.read(context);
  final account = sharedAccountController(services.secureStore);
  // Where a store sells it, the page of the account does too.
  final billing = kinolunePlusLaunched ? plusStoreBillingForPaywall() : null;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (page) => AccountScreen(
        controller: account,
        onWatch: onWatch,
        onAlone: onAlone,
        start: start,
        subscribe: billing == null
            ? null
            : () => unawaited(openPlusPaywall(page, billing)),
        manage: billing == null
            ? null
            : () => unawaited(manageStoreSubscription(billing)),
        cloudSync: sharedCloudSyncController(services.sync, account),
      ),
    ),
  );
}

/// SUB-043: whoever has Kinolune on another device: signs in, or goes
/// straight on to those devices when signed in already (a reinstalled iPhone
/// app still has its account).
void openOwnDevices(
  BuildContext context, {
  VoidCallback? onWatch,
  VoidCallback? onAlone,
}) {
  final services = Services.read(context);
  final account = sharedAccountController(services.secureStore);
  if (!canFindDevices(services, account)) {
    return openAccount(context, onWatch: onWatch, onAlone: onAlone);
  }
  unawaited(
    openFindDevices(
      context,
      account: account,
      cloudSync: sharedCloudSyncController(services.sync, account),
      onWatch: onWatch,
      onAlone: onAlone,
    ),
  );
}

class AccountEntry extends StatelessWidget {
  const AccountEntry({super.key, this.firstRun = false});

  /// On the last page of the first run: an offer, said to be optional.
  final bool firstRun;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final store = Services.maybeOf(context)?.secureStore;
    final c = store == null ? null : sharedAccountController(store);
    return ListenableBuilder(
      listenable: Listenable.merge([c]),
      builder: (context, _) {
        final signedIn = c?.phase == AccountPhase.signedIn;
        return SettingsTile(
          icon: Icons.account_circle_outlined,
          title: firstRun && !signedIn ? l.accountPageOffer : l.accountTitle,
          subtitle: signedIn
              ? c?.account?.label ?? l.accountSignedIn
              : firstRun
              ? l.accountPageOptional
              : l.accountPageOptionalShort,
          subtitleLines: 2,
          onTap: () => openAccount(context),
        );
      },
    );
  }
}

/// The account in Settings and «О программе»: a card of its own over the
/// list, larger than a row of it, its sign and its words on the lines of the
/// signs and the words below. Signed in it has the photo of the account or
/// the picture of the person.
class AccountCard extends StatelessWidget {
  const AccountCard({super.key, this.sign = 34});

  /// How wide the signs of the list under it are; a TV has one list.
  final double sign;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final services = Services.maybeOf(context);
    final store = services?.secureStore;
    final c = store == null ? null : sharedAccountController(store);
    return ListenableBuilder(
      listenable: Listenable.merge([c]),
      builder: (context, _) {
        final signedIn = c?.phase == AccountPhase.signedIn;
        final who = signedIn
            ? c?.account?.label ?? l.accountSignedIn
            : l.accountPageOptionalShort;
        if (!SettingsFound.shows(context, [l.accountTitle, who])) {
          return const SizedBox.shrink();
        }
        final active = signedIn ? services?.profileControl.active : null;
        final wide = d.isTv ? 28.0 : sign;
        final side = d.isTv ? 40.0 : 42.0;
        final card = KFocusable(
          onActivate: () => openAccount(context),
          focusScale: 1,
          light: false,
          shadow: false,
          frame: !d.isTv,
          radius: d.controlRadius,
          semanticLabel: '${l.accountTitle}, $who',
          builder: (context, focused) {
            final plaque = focused && d.isTv;
            final ink = plaque ? KColors.focusLabel : null;
            return AnimatedContainer(
              duration: PaMotion.of(context).duration(KMotion.focus),
              margin: d.isTv ? tvRowMargin : EdgeInsets.zero,
              constraints: BoxConstraints(minHeight: d.isTv ? 56 : 64),
              padding: EdgeInsets.symmetric(
                horizontal: d.isTv ? 16 : 12,
                vertical: d.isTv ? 6 : 10,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(
                  d.isTv ? tvRowRadius : d.controlRadius,
                ),
                color: plaque
                    ? KColors.focusFill
                    : focused
                    ? KColors.overlay(.09)
                    : settingsRowColour(context),
              ),
              child: Row(
                children: [
                  // As wide as a sign of the list; the picture is larger and
                  // stands on the same line.
                  SizedBox(
                    width: wide,
                    height: side,
                    child: OverflowBox(
                      maxWidth: side,
                      child: !signedIn
                          ? Icon(
                              Icons.account_circle_outlined,
                              size: 30,
                              color: ink ?? KColors.textPrimary,
                            )
                          : AccountPhoto(
                              photo: c?.avatar,
                              avatar: AvatarRef.parse(active?.avatar),
                              name: active?.name ?? '',
                              size: side,
                            ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          WholeWords(
                            l.accountTitle,
                            style: theme.titleMedium?.copyWith(color: ink),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            who,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: settingsHintStyle(context)
                                ?.copyWith(color: ink),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Icon(Icons.chevron_right, color: ink ?? KColors.textTertiary),
                ],
              ),
            );
          },
        );
        // A TV has no panels in its lists (DSN-054).
        if (d.isTv) return card;
        // Beside an open group the list has no panel either: its signs stand
        // closer to the edge.
        return KPanel(
          borderRadius: BorderRadius.circular(d.panelRadius * .75),
          padding: EdgeInsets.symmetric(
            horizontal: sign < 34 ? 0 : 6,
            vertical: 6,
          ),
          child: card,
        );
      },
    );
  }
}
