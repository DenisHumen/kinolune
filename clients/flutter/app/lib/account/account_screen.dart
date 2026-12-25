// SPDX-License-Identifier: MPL-2.0
//
// SUB-010 (ADR-0222): the cloud account screen — sign in with Apple or
// Google (through the browser, with a QR code of the page for a TV), "signed
// in as", the subscription status from `Entitlements`, export of the data,
// sign out and account deletion (App Store 5.1.1(v)). Reached only from
// `KinolunePlusAccountSlot`, which builds nothing before the launch (M13).
// Buying the subscription is not here: the store/web purchase (SUB-016)
// plugs in through [AccountScreen.subscribe].

import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../profiles/profile_avatar.dart';
import '../screens/devices_screen.dart';
import '../services/app_services.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_panel.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/moon.dart';
import '../widgets/settings_tiles.dart';
import 'account_backend.dart';
import 'account_controller.dart';
import 'sign_in_page.dart';
import 'sign_in_ways.dart';
import 'sign_in_ways_until.dart';
import '../sync/cloud_sync_controller.dart';
import '../sync/device_sync.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/page_bar.dart';

/// Saves the exported data; returns whether it was saved.
typedef AccountExportSaver = Future<bool> Function(
  BuildContext context,
  List<int> bytes,
);

Future<bool> _saveWithPicker(BuildContext context, List<int> bytes) async {
  final uri = await FilePicker.saveFile(
    fileName: 'kinolune-account.json', // l10n-ignore
    bytes: Uint8List.fromList(bytes),
    mimeType: 'application/json', // l10n-ignore
    dialogTitle: context.l10n.accountExport,
  );
  return uri != null;
}

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.controller,
    this.cloudSync,
    this.openUrl,
    this.saveExport = _saveWithPicker,
    this.subscribe,
  });

  final AccountController controller;

  /// SUB-012: cloud sync of this library (Kinolune+); hidden when null.
  final CloudSyncController? cloudSync;

  /// Opens the sign-in page; default [openExternalLink].
  final AccountUrlOpener? openUrl;
  final AccountExportSaver saveExport;

  /// The purchase flow (SUB-016); without it the screen has no buy button.
  final VoidCallback? subscribe;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  AccountController get _c => widget.controller;

  /// Shows [text] now, replacing an older message instead of queueing
  /// behind it.
  void _say(String text) => ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  /// The way whose page is being opened.
  AccountProvider? _opening;

  /// The sign-in page was opened on this device.
  bool _opened = false;

  /// One moon for the whole way in: it travels ([MoonFlight]).
  final _moonKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    unawaited(_c.loadSignInWays());
  }

  Future<bool> _browse(Uri url) => (widget.openUrl ?? openExternalLink)(url);

  /// On a phone the browser covers the code it asks for: the code goes to
  /// the clipboard first (BUG-157).
  Future<void> _openPage(Uri url) async {
    if (_c.pendingCode case final code?
        when FormFactorScope.of(context) == FormFactor.phone) {
      await Clipboard.setData(ClipboardData(text: code));
    }
    await _browse(url);
    if (mounted) setState(() => _opened = true);
  }

  Future<void> _signIn(AccountProvider provider) async {
    setState(() {
      _opening = provider;
      _opened = false;
    });
    final ok = await _c.signIn(provider, (url) async {
      if (!mounted) return false;
      // A phone shows the code first, a TV is signed in from a phone.
      final byHand =
          KDensity.of(context).isTv ||
          FormFactorScope.of(context) == FormFactor.phone &&
              _c.pendingCode != null;
      if (byHand) return true;
      _opened = true;
      return _browse(url);
    });
    if (!mounted) return;
    setState(() => _opening = null);
    // What went wrong stands on the page itself ([SignInChoice]).
    if (!ok) return;
    final l = context.l10n;
    _say(_c.notSaved ? l.secretsNotSaved : l.accountSignedInDone);
  }

  Widget _moon(double size) => MoonFlight(
    key: _moonKey,
    leg: _c.phase,
    child: MoonLamp(
      size: size,
      rise: true,
      seeking: _c.phase == AccountPhase.waitingForBrowser,
    ),
  );

  Future<void> _signOut() async {
    await _c.signOut();
    if (mounted && _c.notSaved) _say(context.l10n.secretsNotSaved);
  }

  /// The gift code field (the dialog's closing animation still reads it,
  /// so it lives as long as the screen).
  final _giftField = TextEditingController();

  @override
  void dispose() {
    _giftField.dispose();
    super.dispose();
  }

  String _date(int ms) =>
      MaterialLocalizations.of(context)
          .formatMediumDate(DateTime.fromMillisecondsSinceEpoch(ms));

  /// SUB-028: asks for a gift code and redeems it.
  Future<void> _redeemGift() async {
    final l = context.l10n;
    final field = _giftField..clear();
    final code = await showKDialog<String>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context).textTheme;
        OutlineInputBorder capsule(BorderSide side) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: side,
        );
        return KWindow(
          key: const ValueKey('account-gift-dialog'),
          title: l.accountGiftRedeem,
          message: l.accountGiftHint,
          actions: [
            KButton(
              label: l.commonCancel,
              onPressed: () => Navigator.of(context).pop(),
            ),
            KButton(
              key: const ValueKey('account-gift-activate'),
              primary: !KDensity.of(context).isTv,
              label: l.accountGiftActivate,
              onPressed: () => Navigator.of(context).pop(field.text),
            ),
          ],
          // The hint is the shape of a code, no name.
          child: Semantics(
            label: l.accountGiftField,
            child: TextField(
              key: const ValueKey('account-gift-field'),
              controller: field,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              textAlign: TextAlign.center,
              textCapitalization: TextCapitalization.characters,
              style: theme.titleLarge,
              decoration: InputDecoration(
                hintText: 'XXXX-XXXX-XXXX-XXXX', // l10n-ignore
                hintMaxLines: 1,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 16,
                ),
                border: capsule(BorderSide.none),
                enabledBorder: capsule(BorderSide.none),
                focusedBorder: capsule(
                  BorderSide(color: KColors.accentSoft, width: 2),
                ),
              ),
              onSubmitted: (v) => Navigator.of(context).pop(v),
            ),
          ),
        );
      },
    );
    if (code == null || code.trim().isEmpty || !mounted) return;
    try {
      final until = await _c.redeemGift(code);
      if (mounted) _say(l.accountGiftDone(_date(until)));
    } on AccountException catch (e) {
      if (!mounted) return;
      _say(switch (e.code) {
        'gift_code_invalid' => l.accountGiftInvalid,
        'gift_code_unknown' => l.accountGiftUnknown,
        'gift_code_used' => l.accountGiftUsed,
        'gift_code_expired' => l.accountGiftExpired,
        'rate_limited' => l.accountGiftTooMany,
        _ => accountErrorText(l, e.code),
      });
    }
  }

  Future<void> _export() async {
    final l = context.l10n;
    final bytes = await _c.exportData();
    if (!mounted) return;
    if (bytes == null) {
      _say(accountErrorText(l, _c.error ?? 'server'));
      return;
    }
    try {
      if (await widget.saveExport(context, bytes) && mounted) {
        _say(l.accountExportSaved);
      }
    } catch (_) {
      if (mounted) _say(l.accountExportFailed);
    }
  }

  Future<void> _delete() async {
    final l = context.l10n;
    final sure = await confirmDestructive(
      context,
      title: l.accountDeleteTitle,
      message: l.accountDeleteBody,
      confirmLabel: l.accountDelete,
      confirmKey: const ValueKey('account-delete-confirm'),
      cancelKey: const ValueKey('account-delete-cancel'),
    );
    if (!sure || !mounted) return;
    final ok = await _c.deleteAccount();
    if (!mounted) return;
    _say(
      !ok
          ? accountErrorText(l, _c.error ?? 'server')
          : _c.storeSubscriptionMayContinue
          ? l.accountDeletedStoreNote
          : l.accountDeleted,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) => Scaffold(
        // Before there is a person the moon and one sentence are the title.
        appBar: kLargeTitleBar(
          context,
          _c.phase == AccountPhase.signedIn ? l.signInPageAccount : '',
          centerTitle: true,
        ),
        body: switch (_c.phase) {
          AccountPhase.unavailable => MoonPage(
            key: const ValueKey('account-unavailable'),
            title: l.accountUnavailable,
            message: l.accountFreeWithout,
          ),
          AccountPhase.signedOut => SignInChoice(
            controller: _c,
            moon: _moon,
            onSignIn: _signIn,
            openingWith: _c.busy ? _opening : null,
            errorText: switch (_c.error) {
              null => null,
              final e => signInErrorText(l, e),
            },
            onSkip: Navigator.of(context).canPop()
                ? () => Navigator.of(context).pop()
                : null,
          ),
          AccountPhase.waitingForBrowser => SignInWaiting(
            controller: _c,
            moon: _moon,
            opened: _opened,
            onOpen: (url) => unawaited(_openPage(url)),
            onCopied: () => _say(l.signInPageCopied),
          ),
          AccountPhase.signedIn => ListView(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              8,
              d.pageInsets.right,
              d.bottomOf(context) + 24,
            ),
            children: [
              Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: _signedIn(l),
                ),
              ),
            ],
          ),
        },
      ),
    );
  }

  Widget _signedIn(AppLocalizations l) {
    final account = _c.account;
    final sub = _c.subscription;
    final features = _c.allowedFeatures;
    final ban = account?.ban;
    // The remote starts at the first row that does something.
    final tv = KDensity.of(context).isTv;
    final offer = widget.subscribe != null && !sub.status.entitles;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The person first (DSN-054), then what they have, their data, and
        // apart from all of it the one step that cannot be taken back.
        KeyedSubtree(
          key: const ValueKey('account-signed-in'),
          child: _Person(
            title: account == null
                ? l.accountSignedIn
                : l.accountSignedInAs(account.label),
            note: account == null
                ? null
                : switch (account.provider) {
                    AccountProvider.apple => l.accountViaApple,
                    AccountProvider.google => l.accountViaGoogle,
                  },
          ),
        ),
        // SUB-027: why the cloud features stopped, and until when.
        if (ban != null)
          _Rows(key: const ValueKey('account-ban'), [
            SettingsTile(
              icon: Icons.block_rounded,
              leading: Icon(Icons.block_rounded, color: KColors.statusProblem),
              title: l.accountBannedTitle,
              subtitle: switch (ban.untilMs) {
                final u? => l.accountBannedUntil(_date(u)),
                null => l.accountBannedForever,
              },
              subtitleLines: 3,
            ),
            if (ban.reason.isNotEmpty)
              SettingsTile(
                key: const ValueKey('account-ban-reason'),
                icon: Icons.info_outline,
                title: l.accountBannedReason(ban.reason),
                subtitleLines: 3,
              ),
            // SUB-027: Apple does not let us stop an App Store
            // subscription; the user does it in the system settings.
            if (ban.cancelInStore.isNotEmpty)
              SettingsTile(
                key: const ValueKey('account-ban-store'),
                icon: Icons.credit_card_off_outlined,
                title: l.accountBannedStoreTitle,
                subtitle: l.accountBannedStoreHow,
                subtitleLines: 4,
              ),
          ]),
        _Rows([
          SettingsTile(
            key: const ValueKey('account-subscription'),
            icon: Icons.workspace_premium_outlined,
            title: _statusText(l, sub),
            subtitle: _c.offline
                ? l.accountOffline
                : features.isEmpty
                ? null
                : l.accountFeatures(
                    features.map((f) => featureName(l, f)).join(', '),
                  ),
            subtitleLines: 3,
            trailing: _c.busy
                ? const SizedBox.square(
                    dimension: 24,
                    child: PaMoonRing(busy: true, inset: 1.5),
                  )
                : null,
          ),
          if (offer)
            SettingsTile(
              key: const ValueKey('account-subscribe'),
              autofocus: tv,
              icon: Icons.add_circle_outline_rounded,
              title: l.accountSubscribe,
              onTap: widget.subscribe,
            ),
          if (ban == null)
            SettingsTile(
              key: const ValueKey('account-gift'),
              autofocus: tv && !offer,
              icon: Icons.redeem_outlined,
              title: l.accountGiftRedeem,
              subtitle: l.accountGiftHint,
              subtitleLines: 2,
              onTap: _c.busy ? null : () => unawaited(_redeemGift()),
            ),
          SettingsTile(
            key: const ValueKey('account-refresh'),
            autofocus: tv && !offer && ban != null,
            icon: Icons.refresh,
            title: l.accountRefresh,
            onTap: _c.busy ? null : () => unawaited(_c.refresh()),
          ),
        ]),
        _Rows([
          if (Services.maybeOf(context)?.sync case final sync?
              when sync.available)
            SettingsTile(
              key: const ValueKey('account-devices'),
              icon: Icons.devices_rounded,
              title: l.settingsDevicesTitle,
              subtitle: l.settingsDevicesCount(
                sync.devices().where((d) => !d.thisDevice).length,
              ),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const DevicesScreen()),
              ),
            ),
          if (widget.cloudSync case final cloud?)
            ListenableBuilder(
              listenable: cloud,
              builder: (context, _) => SettingsSwitchTile(
                key: const ValueKey('account-cloud-sync'),
                icon: Icons.cloud_sync_outlined,
                title: l.accountCloudSync,
                subtitle: _cloudText(l, cloud),
                value: cloud.state.enabled,
                onChanged: (on) => unawaited(cloud.setEnabled(on)),
              ),
            ),
          SettingsTile(
            key: const ValueKey('account-export'),
            icon: Icons.download_outlined,
            title: l.accountExport,
            subtitle: l.accountExportHint,
            subtitleLines: 2,
            onTap: _c.busy ? null : _export,
          ),
          SettingsTile(
            key: const ValueKey('account-sign-out'),
            icon: Icons.logout,
            title: l.accountSignOut,
            subtitle: l.accountSignOutHint,
            subtitleLines: 2,
            onTap: _c.busy ? null : () => unawaited(_signOut()),
          ),
        ]),
        const SizedBox(height: 12),
        Center(
          child: KButton(
            key: const ValueKey('account-delete'),
            icon: Icons.delete_forever_outlined,
            label: l.accountDelete,
            onPressed: _c.busy ? null : _delete,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          l.accountDeleteHint,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: KColors.textSecondary),
        ),
      ],
    );
  }

  String _statusText(AppLocalizations l, AccountSubscription s) {
    final until = s.expiresAtMs == null
        ? null
        : MaterialLocalizations.of(context).formatMediumDate(
            DateTime.fromMillisecondsSinceEpoch(s.expiresAtMs!),
          );
    return switch (s.status) {
      SubscriptionStatus.none => l.accountPlanNone,
      SubscriptionStatus.expired => l.accountPlanExpired,
      SubscriptionStatus.trial =>
        until == null ? l.accountPlanTrial : l.accountPlanTrialUntil(until),
      SubscriptionStatus.grace => l.accountPlanGrace,
      SubscriptionStatus.active =>
        until == null
            ? l.accountPlanActive
            : s.willRenew
            ? l.accountPlanRenews(until)
            : l.accountPlanEnds(until),
    };
  }
}

/// A group of rows without a name of its own.
class _Rows extends StatelessWidget {
  const _Rows(this.children, {super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: FocusTraversalGroup(
        child: KPanel(
          borderRadius: BorderRadius.circular(d.panelRadius),
          padding: const EdgeInsets.all(6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// Who is signed in: the disc of the person who watches now and the name of
/// the account.
class _Person extends StatelessWidget {
  const _Person({required this.title, this.note});

  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    final active = Services.maybeOf(context)?.profileControl.active;
    final avatar = AvatarRef.parse(active?.avatar);
    const size = 96.0;
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 26),
      child: Column(
        children: [
          PersonLamp(
            key: const ValueKey('account-lamp'),
            avatar: avatar,
            size: size,
            child: ProfileAvatar(
              avatar: avatar,
              name: active?.name ?? '',
              size: size,
            ),
          ),
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: theme.headlineSmall,
            ),
          ),
          if (note case final n?) ...[
            const SizedBox(height: 4),
            Text(
              n,
              textAlign: TextAlign.center,
              style: theme.bodyMedium?.copyWith(color: KColors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// A feature of `Entitlements` (ADR-0136 §2) in words.
String featureName(AppLocalizations l, String feature) => switch (feature) {
  'remote_relay' => l.accountFeatureRemoteRelay,
  'cloud_sync' => l.accountFeatureCloudSync,
  'push' => l.accountFeaturePush,
  'provider_quota' => l.accountFeatureProviderQuota,
  'ai' => l.accountFeatureAi,
  'beta_channel' => l.accountFeatureBetaChannel,
  'cosmetics' => l.accountFeatureCosmetics,
  'achievements' => l.accountFeatureAchievements,
  _ => feature,
};

/// An [AccountException.code] in words.
/// The status line of cloud sync (SUB-012).
String _cloudText(AppLocalizations l, CloudSyncController c) {
  if (c.busy) return l.accountCloudSyncBusy;
  if (c.blocked == 'plus_required') return l.accountCloudSyncNeedsPlus;
  final s = c.state;
  if (!s.enabled) return l.accountCloudSyncHint;
  if (s.error == FolderSyncError.unpaired) return l.accountCloudSyncUnpaired;
  if (s.error != null || c.blocked != null) return l.accountCloudSyncFailed;
  if (s.readOnly) return l.accountCloudSyncReadOnly;
  if (s.lastSync == null) return l.accountCloudSyncHint;
  return s.devices == 0
      ? l.accountCloudSyncDoneAlone
      : l.accountCloudSyncDone(s.devices);
}

String accountErrorText(AppLocalizations l, String code) => switch (code) {
  'network' => l.accountErrorNetwork,
  'denied' => l.accountErrorDenied,
  // A native sheet handed an identity token that was already used: ask
  // again, like an expired sign-in page.
  'expired' || 'id_token_reused' => l.accountErrorExpired,
  'unauthorized' => l.accountErrorUnauthorized,
  // BUG-259: the keychain did not take the session.
  'not_saved' => l.secretsNotSaved,
  _ => l.accountErrorServer,
};
