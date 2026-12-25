// SPDX-License-Identifier: MPL-2.0
//
// The way to the account (DSN-054): a row at the top of Settings, which is
// what the picture of the person on Home opens, and a quiet row on the last
// page of the first run. Signed in, the row says who.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sync/cloud_sync_controller.dart';
import '../widgets/kinolune_plus.dart';
import '../widgets/settings_tiles.dart';
import 'account_controller.dart';
import 'account_screen.dart';

/// Whether this build has accounts at all.
bool get accountOffered => kinolunePlusLaunched || kinolunePlusActive;

void openAccount(BuildContext context) {
  final services = Services.read(context);
  final account = sharedAccountController(services.secureStore);
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => AccountScreen(
        controller: account,
        cloudSync: sharedCloudSyncController(services.sync, account),
      ),
    ),
  );
}

class AccountEntry extends StatelessWidget {
  const AccountEntry({super.key, this.trailing, this.firstRun = false});

  final Widget? trailing;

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
          title: firstRun && !signedIn
              ? l.signInPageOffer
              : l.signInPageAccount,
          subtitle: signedIn
              ? c?.account?.label ?? l.accountSignedIn
              : l.signInPageOptional,
          subtitleLines: 2,
          trailing: trailing,
          onTap: () => openAccount(context),
        );
      },
    );
  }
}
