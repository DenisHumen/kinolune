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
  const AccountCard({super.key, this.sign = 34, this.more});

  /// How wide the signs of the list under it are; a TV has one list.
  final double sign;

  /// A second row of the same card: the subscription (DSN-076).
  final Widget? more;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final services = Services.maybeOf(context);
    final store = services?.secureStore;
    final c = store == null ? null : sharedAccountController(store);
    return ListenableBuilder(
      listenable: Listenable.merge([c]),
      builder: (context, _) {
        final signedIn = c?.phase == AccountPhase.signedIn;
        final who = signedIn
            ? c?.account?.ban != null
                  ? l.accountBannedTitle
                  : c?.account?.label ?? l.accountSignedIn
            : l.accountPageOptionalShort;
        final shown = SettingsFound.shows(context, [l.accountTitle, who]);
        final more = this.more;
        if (!shown && more == null) return const SizedBox.shrink();
        final active = signedIn ? services?.profileControl.active : null;
        final side = d.isTv ? 40.0 : 42.0;
        final rows = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (shown)
              AccountCardRow(
                sign: sign,
                side: side,
                title: l.accountTitle,
                hint: who,
                onTap: () => openAccount(context),
                picture: (ink) => !signedIn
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
            // UI-073: a hairline between the rows of one panel.
            if (shown && more != null && !d.isTv)
              Divider(
                height: 1,
                thickness: .5,
                indent: 12 + sign + 14,
                color: KColors.stroke,
              ),
            ?more,
          ],
        );
        // A TV has no panels in its lists (DSN-054).
        if (d.isTv) return rows;
        // Beside an open group the list has no panel either: its signs stand
        // closer to the edge.
        return KPanel(
          borderRadius: BorderRadius.circular(d.panelRadius * .75),
          padding: EdgeInsets.symmetric(
            horizontal: sign < 34 ? 0 : 6,
            vertical: 6,
          ),
          child: rows,
        );
      },
    );
  }
}

/// A row of [AccountCard]: a picture, two lines, a chevron.
class AccountCardRow extends StatelessWidget {
  const AccountCardRow({
    super.key,
    required this.sign,
    required this.picture,
    required this.title,
    required this.hint,
    required this.onTap,
    this.side = 30,
    this.busy = false,
  });

  /// How wide the signs of the list below are ([AccountCard.sign]).
  final double sign;

  /// How large the picture is: it may be larger than a sign and stands on
  /// the same line.
  final double side;

  /// The picture; its argument is the ink of a row in focus on a TV.
  final Widget Function(Color? ink) picture;
  final String title;
  final String hint;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    // BUG-496: each row is a button of its own for a screen reader.
    return Semantics(
      container: true,
      child: KFocusable(
        onActivate: busy ? null : onTap,
        focusScale: 1,
        light: false,
        shadow: false,
        frame: !d.isTv,
        radius: d.controlRadius,
        semanticLabel: hint.isEmpty ? title : '$title, $hint',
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
                SizedBox(
                  width: d.isTv ? 28 : sign,
                  height: side,
                  child: OverflowBox(
                    minWidth: 0,
                    maxWidth: side,
                    child: ExcludeSemantics(child: picture(ink)),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: ExcludeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        WholeWords(
                          title,
                          style: theme.titleMedium?.copyWith(color: ink),
                        ),
                        if (hint.isNotEmpty) ...[
                          const SizedBox(height: 1),
                          Text(
                            hint,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: settingsHintStyle(context)
                                ?.copyWith(color: ink),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                if (busy)
                  SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: ink ?? KColors.textTertiary,
                    ),
                  )
                else
                  Icon(Icons.chevron_right, color: ink ?? KColors.textTertiary),
              ],
            ),
          );
        },
      ),
    );
  }
}
