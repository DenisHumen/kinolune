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

import '../branding.dart' show kPrivacyPolicyUrl;
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/external_links.dart';
import '../widgets/qr_code.dart';
import '../widgets/settings_tiles.dart';
import 'account_backend.dart';
import 'account_controller.dart';
import 'sign_in_ways.dart';
import '../sync/cloud_sync_controller.dart';
import '../sync/device_sync.dart';
import '../widgets/k_overlays.dart';
import '../widgets/kinolune_plus.dart' show kinolunePlusLaunched;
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

  /// The page opens on this very screen: show the code first, with a button
  /// that copies it and goes on.
  bool get _codeFirst =>
      FormFactorScope.of(context) == FormFactor.phone && _c.pendingCode != null;

  Future<void> _openPage(Uri url) async {
    if (_c.pendingCode case final code? when _codeFirst) {
      await Clipboard.setData(ClipboardData(text: code));
    }
    await (widget.openUrl ?? openExternalLink)(url);
  }

  Future<void> _signIn(AccountProvider provider) async {
    final ok = await _c.signIn(provider, (url) async {
      // BUG-157: on a phone the browser would cover the code it asks for.
      if (_codeFirst) return true;
      return (widget.openUrl ?? openExternalLink)(url);
    });
    if (!mounted) return;
    if (ok) {
      final l = context.l10n;
      _say(_c.notSaved ? l.secretsNotSaved : l.accountSignedInDone);
    } else if (_c.error != null) {
      _say(accountErrorText(context.l10n, _c.error!));
    }
  }

  Future<void> _signOut() async {
    await _c.signOut();
    if (mounted && _c.notSaved) _say(context.l10n.secretsNotSaved);
  }

  @override
  void initState() {
    super.initState();
    unawaited(_c.loadSignInWays());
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
      builder: (context) => AlertDialog(
        key: const ValueKey('account-gift-dialog'),
        title: Text(l.accountGiftRedeem),
        content: TextField(
          key: const ValueKey('account-gift-field'),
          controller: field,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: l.accountGiftField,
            hintText: 'XXXX-XXXX-XXXX-XXXX', // l10n-ignore
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.commonCancel),
          ),
          TextButton(
            key: const ValueKey('account-gift-activate'),
            onPressed: () => Navigator.of(context).pop(field.text),
            child: Text(l.accountGiftActivate),
          ),
        ],
      ),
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
    final sure = await showKDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.accountDeleteTitle),
        content: Text(l.accountDeleteBody),
        actions: [
          TextButton(
            key: const ValueKey('account-delete-cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('account-delete-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.accountDelete),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final ok = await _c.deleteAccount();
    if (!mounted) return;
    _say(
      !ok
          ? _c.error == 'unauthorized'
                ? l.accountDeleteSessionEnded
                : accountErrorText(l, _c.error ?? 'server')
          : _c.storeSubscriptionMayContinue
          ? l.accountDeletedStoreNote
          : l.accountDeleted,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: kLargeTitleBar(context, l.accountTitle),
      body: ListenableBuilder(
        listenable: _c,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            switch (_c.phase) {
              AccountPhase.unavailable => SettingsTile(
                key: const ValueKey('account-unavailable'),
                icon: Icons.cloud_off_outlined,
                title: l.accountUnavailable,
                subtitle: l.accountFreeWithout,
                subtitleLines: 3,
              ),
              AccountPhase.signedOut => _signedOut(l),
              AccountPhase.waitingForBrowser => _waiting(l),
              AccountPhase.signedIn => _signedIn(l),
            },
          ],
        ),
      ),
    );
  }

  Widget _signedOut(AppLocalizations l) => SettingsSection(
    key: const ValueKey('account-signed-out'),
    icon: Icons.account_circle_outlined,
    title: l.accountSignInTitle,
    subtitle: l.accountSignInHint,
    children: [
      for (final way in _c.signInWays)
        Semantics(
          label: signInWaySemantics(l, way),
          button: true,
          enabled: way.ready,
          excludeSemantics: !way.ready,
          child: SettingsTile(
            key: switch (way.provider) {
              AccountProvider.apple => const ValueKey('account-sign-in-apple'),
              AccountProvider.google => const ValueKey(
                'account-sign-in-google',
              ),
            },
            icon: switch (way.provider) {
              AccountProvider.apple => Icons.apple,
              AccountProvider.google => Icons.g_mobiledata,
            },
            title: signInWayTitle(l, way),
            subtitle: signInWayNote(l, way),
            onTap: _c.busy || !way.ready ? null : () => _signIn(way.provider),
          ),
        ),
      for (final text in [l.accountFreeGives, l.accountFreeWithout])
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(text, style: Theme.of(context).textTheme.bodySmall),
        ),
      SettingsLinkTile(
        key: const ValueKey('account-privacy'),
        icon: Icons.privacy_tip_outlined,
        title: l.accountPrivacy,
        url: kPrivacyPolicyUrl,
      ),
    ],
  );

  /// The confirmation code, large, with what to do with it (and what not).
  Widget _code(AppLocalizations l, String code) {
    final theme = Theme.of(context);
    return Padding(
      key: const ValueKey('account-sign-in-code'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          Text(
            l.accountSignInCode,
            style: theme.textTheme.titleSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          // Read out letter by letter by screen readers.
          Semantics(
            label: code.split('').join(' '),
            excludeSemantics: true,
            child: Text(
              code,
              style: theme.textTheme.headlineMedium?.copyWith(
                letterSpacing: 4,
                fontWeight: FontWeight.w600,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l.accountSignInCodeHint,
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _waiting(AppLocalizations l) {
    final url = _c.pendingUrl;
    final code = _c.pendingCode;
    final codeFirst = _codeFirst;
    return SettingsSection(
      key: const ValueKey('account-waiting'),
      icon: Icons.open_in_browser,
      title: l.accountWaitingBrowser,
      subtitle: _c.reconnecting
          ? l.accountReconnecting
          : codeFirst
          ? l.accountCodeFirstHint
          : l.accountWaitingHint,
      children: [
        if (code != null) _code(l, code),
        if (url != null) ...[
          if (!codeFirst) ...[
            Center(child: QrCodeView(data: url.toString(), size: 180)),
            const SizedBox(height: 8),
          ],
          SettingsTile(
            key: const ValueKey('account-open-browser'),
            icon: Icons.open_in_new,
            title: codeFirst ? l.accountCopyCodeOpen : l.accountOpenBrowser,
            onTap: () => unawaited(_openPage(url)),
          ),
        ],
        SettingsTile(
          key: const ValueKey('account-cancel-sign-in'),
          icon: Icons.close,
          title: l.commonCancel,
          onTap: _c.cancelSignIn,
        ),
      ],
    );
  }

  Widget _signedIn(AppLocalizations l) {
    final account = _c.account;
    final sub = _c.subscription;
    final features = _c.allowedFeatures;
    final ban = account?.ban;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // SUB-027: why the cloud features stopped, and until when.
        if (ban != null)
          SettingsSection(
            key: const ValueKey('account-ban'),
            icon: Icons.block_outlined,
            title: l.accountBannedTitle,
            subtitle: switch (ban.untilMs) {
              final u? => l.accountBannedUntil(_date(u)),
              null => l.accountBannedForever,
            },
            children: [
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
            ],
          ),
        SettingsSection(
          key: const ValueKey('account-signed-in'),
          icon: Icons.account_circle_outlined,
          title: account == null
              ? l.accountSignedIn
              : l.accountSignedInAs(account.label),
          subtitle: account == null
              ? null
              : switch (account.provider) {
                  AccountProvider.apple => l.accountViaApple,
                  AccountProvider.google => l.accountViaGoogle,
                },
          children: [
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
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            ),
            if (widget.subscribe != null && !sub.status.entitles)
              SettingsTile(
                key: const ValueKey('account-subscribe'),
                icon: Icons.shopping_bag_outlined,
                title: l.accountSubscribe,
                onTap: widget.subscribe,
              ),
            if (ban == null)
              SettingsTile(
                key: const ValueKey('account-gift'),
                icon: Icons.redeem_outlined,
                title: l.accountGiftRedeem,
                subtitle: l.accountGiftHint,
                subtitleLines: 2,
                onTap: _c.busy ? null : () => unawaited(_redeemGift()),
              ),
            // SUB-040: no switch that only answers "Kinolune+ needed" while
            // Kinolune+ cannot be bought.
            if (widget.cloudSync case final cloud?
                when kinolunePlusLaunched ||
                    _c.cloudAllowed ||
                    cloud.state.enabled)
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
              key: const ValueKey('account-refresh'),
              icon: Icons.refresh,
              title: l.accountRefresh,
              onTap: _c.busy ? null : () => unawaited(_c.refresh()),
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
            SettingsTile(
              key: const ValueKey('account-delete'),
              icon: Icons.delete_forever_outlined,
              title: l.accountDelete,
              subtitle: l.accountDeleteHint,
              subtitleLines: 2,
              onTap: _c.busy ? null : _delete,
            ),
          ],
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
  'remote_control' => l.accountFeatureRemoteControl,
  _ => feature,
};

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

/// The words of an [AccountException.code].
String accountErrorText(AppLocalizations l, String code) =>
    signInErrorText(l, code);
