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
import '../services/app_services.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_panel.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/moon.dart';
import '../widgets/qr_code.dart';
import '../widgets/settings_tiles.dart';
import 'account_backend.dart';
import 'account_controller.dart';
import '../sync/cloud_sync_controller.dart';
import '../sync/device_sync.dart';
import '../widgets/k_overlays.dart';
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
      _say(context.l10n.accountSignedInDone);
    } else if (_c.error != null) {
      _say(accountErrorText(context.l10n, _c.error!));
    }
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
    return Scaffold(
      appBar: kLargeTitleBar(context, l.accountTitle, centred: true),
      body: ListenableBuilder(
        listenable: _c,
        builder: (context, _) => ListView(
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
                child: switch (_c.phase) {
                  AccountPhase.unavailable => _message(
                    key: const ValueKey('account-unavailable'),
                    title: l.accountUnavailable,
                    text: l.accountFreeWithout,
                  ),
                  AccountPhase.signedOut => _signedOut(l),
                  AccountPhase.waitingForBrowser => _waiting(l),
                  AccountPhase.signedIn => _signedIn(l),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The moon over a page without a person: one sentence and what it means.
  Widget _message({Key? key, required String title, required String text}) {
    final theme = Theme.of(context).textTheme;
    final d = KDensity.of(context);
    return Column(
      key: key,
      children: [
        MoonLamp(size: d.isTv ? 130 : 190, rise: true),
        const SizedBox(height: 4),
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: theme.headlineLarge,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          text,
          textAlign: TextAlign.center,
          style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _signedOut(AppLocalizations l) => Column(
    key: const ValueKey('account-signed-out'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _message(title: l.accountSignInTitle, text: l.accountSignInHint),
      _Rows([
        SettingsTile(
          key: const ValueKey('account-sign-in-apple'),
          autofocus: KDensity.of(context).isTv,
          icon: Icons.apple,
          title: l.accountSignInApple,
          onTap: _c.busy ? null : () => _signIn(AccountProvider.apple),
        ),
        SettingsTile(
          key: const ValueKey('account-sign-in-google'),
          icon: Icons.g_mobiledata,
          title: l.accountSignInGoogle,
          onTap: _c.busy ? null : () => _signIn(AccountProvider.google),
        ),
      ]),
      Text(
        l.accountFreeWithout,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: KColors.textSecondary),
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
              style: theme.textTheme.displayMedium?.copyWith(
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
      subtitle: codeFirst ? l.accountCodeFirstHint : l.accountWaitingHint,
      children: [
        if (code != null) _code(l, code),
        if (url != null) ...[
          if (!codeFirst) ...[
            Center(child: QrCodeView(data: url.toString(), size: 180)),
            const SizedBox(height: 8),
          ],
          SettingsTile(
            key: const ValueKey('account-open-browser'),
            autofocus: KDensity.of(context).isTv,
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
        _Rows([
          SettingsTile(
            key: const ValueKey('account-subscription'),
            autofocus: KDensity.of(context).isTv,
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
          if (widget.subscribe != null && !sub.status.entitles)
            SettingsTile(
              key: const ValueKey('account-subscribe'),
              icon: Icons.add_circle_outline_rounded,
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
          SettingsTile(
            key: const ValueKey('account-refresh'),
            icon: Icons.refresh,
            title: l.accountRefresh,
            onTap: _c.busy ? null : () => unawaited(_c.refresh()),
          ),
        ]),
        _Rows([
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
            onTap: _c.busy ? null : () => unawaited(_c.signOut()),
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
  const _Rows(this.children);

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
  _ => l.accountErrorServer,
};
