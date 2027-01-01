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
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

import '../flavor.dart';
import '../integration/player.dart' show ScrollFade;
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../profiles/profile_avatar.dart';
import '../services/app_services.dart';
import '../services/external_links.dart';
import '../store_payments.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/k_panel.dart';
import '../widgets/long_press_menu.dart'
    show LongPressMenuAction, confirmDestructive, showLongPressMenu;
import '../widgets/moon.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/whole_words.dart';
import 'account_backend.dart';
import 'account_controller.dart';
import 'account_devices_screen.dart';
import 'account_photo.dart';
import 'photo_square.dart';
import 'sign_in_page.dart';
import 'sign_in_ways.dart';
import '../sync/cloud_sync_controller.dart';
import '../sync/device_sync.dart';
import '../sync/find_devices.dart';
import '../widgets/k_overlays.dart';
import '../widgets/k_window.dart';
import '../widgets/kinolune_plus.dart' show kinolunePlusLaunched;
import '../widgets/page_bar.dart';

/// Saves the exported data; returns whether it was saved.
typedef AccountExportSaver = Future<bool> Function(
  BuildContext context,
  List<int> bytes,
);

/// Lets the person choose a picture for the account ([pickPhotoFile]).
typedef AccountPhotoPicker = Future<Uint8List?> Function(String title);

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
    this.pickPhoto = pickPhotoFile,
    this.subscribe,
    this.manage,
    this.onWatch,
    this.onAlone,
    this.start,
    this.giftCodes = StorePayments.giftCodes,
  });

  /// Whether gift codes are taken here.
  final bool giftCodes;

  /// SUB-043: «Смотреть» once the other devices let this one in.
  final VoidCallback? onWatch;

  /// The first run goes on: the account has no other devices (SUB-051).
  final VoidCallback? onAlone;

  /// BUG-488: pressed on a page before this one: the sign-in begins at once.
  final AccountProvider? start;

  final AccountController controller;

  /// SUB-012: cloud sync of this library (Kinolune+); hidden when null.
  final CloudSyncController? cloudSync;

  /// Opens the sign-in page; default [openSignInLink].
  final AccountUrlOpener? openUrl;
  final AccountExportSaver saveExport;
  final AccountPhotoPicker pickPhoto;

  /// The purchase flow (SUB-016); without it the screen has no buy button.
  final VoidCallback? subscribe;

  /// Opens the subscription in the store, where it is cancelled; null where
  /// this build has no store.
  final VoidCallback? manage;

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

  /// The sign-in page was opened on this device.
  bool _opened = false;

  /// One moon for the whole way in: it travels ([MoonFlight]).
  final _moonKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _phase = _c.phase;
    _c.addListener(_phaseChanged);
    unawaited(_c.loadSignInWays());
    // A refresh that is running brings the photo itself.
    if (!_c.busy) _c.avatar.lookNow();
    if (widget.start case final way? when _c.phase == AccountPhase.signedOut) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // BUG-794: one of an earlier page still asks for its session. The same
        // way goes on, for it is approved already; another one replaces it.
        if (_c.reconnecting && _c.signingInWith != way) _c.cancelSignIn();
        if (!_c.busy) unawaited(_signIn(way));
      });
    }
  }

  Future<bool> _browse(Uri url) => (widget.openUrl ?? openSignInLink)(url);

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
    setState(() => _opened = false);
    final ok = await _c.signIn(
      provider,
      (url) async {
        if (!mounted) return false;
        // A phone shows the code first, a TV is signed in from a phone.
        final byHand =
            KDensity.of(context).isTv ||
            FormFactorScope.of(context) == FormFactor.phone &&
                _c.pendingCode != null;
        if (byHand) return true;
        _opened = true;
        return _browse(url);
      },
      language: Localizations.localeOf(context).languageCode,
      browserHere: !KDensity.of(context).isTv,
    );
    if (!mounted) return;
    // What went wrong stands on the page itself ([SignInChoice]).
    if (!ok) {
      // The ways may have been lost with it, or changed (BUG-794).
      if (_c.error != null) unawaited(_c.loadSignInWays());
      return;
    }
    final l = context.l10n;
    _say(_c.notSaved ? l.secretsNotSaved : l.accountSignedInDone);
  }

  /// SUB-043: a sign-in, here or finished after a restart of the app, goes
  /// straight on to the person's other devices.
  void _phaseChanged() {
    final before = _phase;
    _phase = _c.phase;
    if (_phase != AccountPhase.signedIn || before == _phase || !mounted) return;
    if (_opened) unawaited(returnFromBrowser());
    // Nobody to look for in an account made just now.
    if (_c.isNew && widget.onAlone != null) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      return widget.onAlone!();
    }
    final services = Services.maybeOf(context);
    if (services != null && canFindDevices(services, _c)) _findDevices();
  }

  void _findDevices() => unawaited(
    openFindDevices(
      context,
      account: _c,
      cloudSync: widget.cloudSync,
      onWatch: widget.onWatch,
      onAlone: widget.onAlone,
    ),
  );

  /// BUG-416: the account first. A session that is over ends there, and this
  /// page asks to sign in again and says why.
  Future<void> _repeatCloud(CloudSyncController cloud) async {
    await _c.refresh();
    if (mounted && _c.phase == AccountPhase.signedIn) await cloud.repeat();
  }

  late AccountPhase _phase = _c.phase;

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
    _c.removeListener(_phaseChanged);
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

  /// SUB-042: what can be done with the photo here. A TV has no files to
  /// choose from, a blocked account may only take its photo away.
  ({bool choose, bool remove}) get _photoWays {
    final photo = _c.avatar;
    return (
      choose:
          photo.supported &&
          _c.account?.ban == null &&
          !KDensity.of(context).isTv,
      remove: photo.supported && photo.exists,
    );
  }

  /// The file window is open or the picture is being made smaller.
  bool _preparingPhoto = false;

  Future<void> _editPhoto(Rect? anchor) async {
    final l = context.l10n;
    final ways = _photoWays;
    if (_preparingPhoto || _c.avatar.saving) return;
    if (!ways.remove) return ways.choose ? _choosePhoto() : null;
    if (!ways.choose) return _removePhoto();
    final action = await showLongPressMenu<Future<void> Function()>(
      context,
      label: l.accountPhotoChange,
      anchor: anchor,
      sections: [
        [
          LongPressMenuAction(
            key: const ValueKey('account-photo-choose'),
            value: _choosePhoto,
            icon: Icons.photo_library_outlined,
            label: l.accountPhotoChoose,
          ),
          LongPressMenuAction(
            key: const ValueKey('account-photo-remove'),
            value: _removePhoto,
            icon: Icons.delete_outline_rounded,
            label: l.accountPhotoRemove,
            destructive: true,
          ),
        ],
      ],
    );
    if (mounted) await action?.call();
  }

  Future<void> _choosePhoto() async {
    final l = context.l10n;
    final whose = _c.account?.id;
    setState(() => _preparingPhoto = true);
    try {
      final file = await widget.pickPhoto(l.accountPhotoChoose);
      if (file == null) return;
      final png = await squarePhoto(file);
      // Signed out, or in to another account, while the window was open.
      if (!mounted || whose == null || _c.account?.id != whose) return;
      if (await _c.avatar.set(png) && mounted) _say(l.accountPhotoSaved);
    } on PhotoException catch (e) {
      if (!mounted) return;
      _say(switch (e.problem) {
        PhotoProblem.tooLarge => l.accountPhotoTooLarge,
        PhotoProblem.unreadable => l.accountPhotoUnreadable,
      });
    } on AccountException catch (e) {
      if (mounted) _say(_photoError(l, e.code));
    } catch (e) {
      // No file window on this system, or it gave a file nobody can read.
      debugPrint('Photo not chosen: ${e.runtimeType}');
      if (mounted) _say(l.accountPhotoUnreadable);
    } finally {
      if (mounted) setState(() => _preparingPhoto = false);
    }
  }

  Future<void> _removePhoto() async {
    final l = context.l10n;
    final whose = _c.account?.id;
    final sure = await confirmDestructive(
      context,
      title: l.accountPhotoRemoveTitle,
      message: _c.account?.provider == AccountProvider.google
          ? l.accountPhotoRemoveNote
          : null,
      confirmLabel: l.accountPhotoRemove,
      confirmKey: const ValueKey('account-photo-remove-confirm'),
      cancelKey: const ValueKey('account-photo-remove-cancel'),
    );
    if (!sure || !mounted || _c.account?.id != whose) return;
    try {
      if (await _c.avatar.remove() && mounted) _say(l.accountPhotoRemoved);
    } on AccountException catch (e) {
      if (mounted) _say(_photoError(l, e.code));
    }
  }

  String _photoError(AppLocalizations l, String code) => switch (code) {
    'account_banned' => l.accountBannedTitle,
    'rate_limited' => l.accountPhotoTooMany,
    'network' => l.accountErrorNetwork,
    'unauthorized' => l.accountErrorUnauthorized,
    _ => l.accountPhotoFailed,
  };

  Future<void> _delete() async {
    final l = context.l10n;
    final sure = await confirmDestructive(
      context,
      title: l.accountDeleteTitle,
      message: l.accountDeleteBody,
      confirmLabel: l.filesDelete,
      confirmKey: const ValueKey('account-delete-confirm'),
      cancelKey: const ValueKey('account-delete-cancel'),
    );
    if (!sure || !mounted) return;
    final ok = await _c.deleteAccount();
    if (!mounted) return;
    if (ok && _c.storeSubscriptionMayContinue) return _tellStoreGoesOn();
    _say(
      !ok
          ? _c.error == 'unauthorized'
                ? l.accountDeleteSessionEnded
                : accountErrorText(l, _c.error ?? 'server')
          : l.accountDeleted,
    );
  }

  /// BUG-732: it costs money until it is cancelled, so this stays until it is
  /// closed.
  Future<void> _tellStoreGoesOn() => showKDialog<void>(
    context: context,
    builder: (context) {
      final l = context.l10n;
      return KWindow(
        key: const ValueKey('account-deleted-store'),
        title: l.accountDeleted,
        message: l.accountDeletedStoreNote,
        actions: [
          KButton(
            key: const ValueKey('account-deleted-close'),
            autofocus: widget.manage == null && KDensity.of(context).isTv,
            label: l.sourcesClose,
            onPressed: () => Navigator.of(context).pop(),
          ),
          if (widget.manage case final manage?)
            KButton(
              key: const ValueKey('account-deleted-manage'),
              primary: !KDensity.of(context).isTv,
              autofocus: KDensity.of(context).isTv,
              label: l.plusPaywallManage,
              onPressed: manage,
            ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) => Scaffold(
        // The page says its name itself: the moon and one sentence, then the
        // person.
        appBar: kLargeTitleBar(context, '', centerTitle: true),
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
            openingWith: _c.busy ? _c.signingInWith : null,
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
            onCopied: () => _say(l.accountPageCopied),
          ),
          AccountPhase.signedIn => // The rows melt under the bar, not along a hard line.
          ScrollFade(
            extent: 28,
            child: ListView(
              // BUG-756: an index makes a node around all the rows; cut at the edge as
              // they scroll, it holds them still for a screen reader on Windows.
              addSemanticIndexes: false,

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
          ),
        },
      ),
    );
  }

  Widget _signedIn(AppLocalizations l) {
    final account = _c.account;
    final sub = _c.subscription;
    // A store brings its own updates only: no beta ones to promise there.
    final features = [
      for (final f in _c.allowedFeatures)
        if (AppFlavor.selfUpdate || f != 'beta_channel') f,
    ];
    final ban = account?.ban;
    // The remote starts at the first row that does something.
    final tv = KDensity.of(context).isTv;
    // BUG-498: nothing is sold to a blocked account, it could not use it.
    final offer =
        ban == null && widget.subscribe != null && !sub.status.entitles;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The person first (DSN-054), then what they have, their data, and
        // apart from all of it the one step that cannot be taken back.
        KeyedSubtree(
          key: const ValueKey('account-signed-in'),
          child: _person(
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
              subtitleLines: wholeSubtitle,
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
                subtitleLines: wholeSubtitle,
              ),
          ]),
        _Rows([
          SettingsTile(
            key: const ValueKey('account-subscription'),
            icon: Icons.workspace_premium_outlined,
            title: _statusText(l, sub),
            subtitle: _c.offline
                ? l.accountOffline
                : _c.purchaseNotLinked
                ? l.accountPurchaseNotLinked
                : features.isEmpty
                // There is no way to get it yet, and it says so.
                ? (kinolunePlusLaunched || sub.status.entitles
                      ? null
                      : AppFlavor.isFull
                      ? l.accountPagePlanLater
                      : null)
                : l.accountFeatures(
                    [
                      for (final f in features)
                        if (!_notYet.contains(f)) featureName(l, f),
                    ].join(', '),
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
          if (ban == null && widget.giftCodes)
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
            autofocus: tv && !offer && (ban != null || !widget.giftCodes),
            icon: Icons.refresh,
            title: l.accountRefresh,
            onTap: _c.busy ? null : () => unawaited(_c.refresh()),
          ),
        ]),
        // SUB-043: no other device yet, and the search was left.
        if (Services.maybeOf(context) case final services?
            when ban == null && canFindDevices(services, _c))
          _Rows([
            SettingsTile(
              key: const ValueKey('account-find-devices'),
              icon: Icons.devices_rounded,
              title: l.findDevicesAction,
              subtitle: l.findDevicesActionHint,
              subtitleLines: 2,
              onTap: _findDevices,
            ),
          ]),
        _Rows([
          // SUB-040: no switch that only answers "Kinolune+ needed" while
          // Kinolune+ cannot be bought.
          if (widget.cloudSync case final cloud?
              when ban == null &&
                  (kinolunePlusLaunched ||
                      _c.cloudAllowed ||
                      cloud.state.enabled))
            ListenableBuilder(
              listenable: cloud,
              builder: (context, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SettingsSwitchTile(
                    key: const ValueKey('account-cloud-sync'),
                    icon: Icons.cloud_sync_outlined,
                    title: l.accountCloudSync,
                    subtitle: _cloudText(l, cloud),
                    value: cloud.state.enabled,
                    onChanged: (on) => unawaited(cloud.setEnabled(on)),
                  ),
                  if (cloud.step case final step?
                      when cloud.state.enabled &&
                          (cloud.keys ||
                              step == AccountStep.ask ||
                              step == AccountStep.off))
                    SettingsSwitchTile(
                      key: const ValueKey('account-keys'),
                      icon: Icons.key_outlined,
                      title: l.accountKeys,
                      subtitle: cloud.keysFailed
                          ? l.detailActionFailed
                          : cloud.keys
                          ? l.accountKeysOnHint
                          : l.accountKeysOffHint,
                      value: cloud.keys,
                      onChanged: (on) => unawaited(cloud.setKeys(on)),
                    ),
                  if (cloud.canRepeat)
                    SettingsTile(
                      key: const ValueKey('account-cloud-sync-retry'),
                      icon: Icons.refresh_rounded,
                      title: l.commonScreenErrorRetry,
                      onTap: _c.busy || cloud.busy
                          ? null
                          : () => unawaited(_repeatCloud(cloud)),
                    ),
                ],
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
          // BUG-410: a lost phone is signed out from here.
          if (_c.knowsDevices)
            SettingsTile(
              key: const ValueKey('account-devices'),
              icon: Icons.devices_rounded,
              title: l.accountDevicesTitle,
              // BUG-679: what waits for the others here waits for a place.
              subtitle: switch (_c.deviceRefused) {
                null => l.accountDevicesHint,
                AccountController.deviceRotationLimit =>
                  '${l.findDevicesTooOften}. ${l.findDevicesTooOftenHint}',
                _ => '${l.findDevicesFull}. ${l.findDevicesFullHint}',
              },
              subtitleLines: _c.deviceRefused == null ? 2 : 4,
              onTap: _c.busy
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => AccountDevicesScreen(controller: _c),
                      ),
                    ),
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
        Semantics(
          container: true,
          child: Text(
            l.accountDeleteHint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: KColors.textSecondary),
          ),
        ),
      ],
    );
  }

  /// Who is signed in: the photo of the account (SUB-042) or the disc of the
  /// person who watches now, and the name of the account.
  Widget _person({required String title, String? note}) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final active = Services.maybeOf(context)?.profileControl.active;
    final avatar = AvatarRef.parse(active?.avatar);
    const size = 96.0;
    final disc = PersonLamp(
      key: const ValueKey('account-lamp'),
      avatar: avatar,
      size: size,
      child: AccountPhoto(
        photo: _c.avatar,
        avatar: avatar,
        name: active?.name ?? '',
        size: size,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 26),
      child: ListenableBuilder(
        listenable: _c.avatar,
        builder: (context, _) {
          final ways = _photoWays;
          final busy = _preparingPhoto || _c.avatar.saving;
          return Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  if (ways.choose || ways.remove)
                    // The same as the button below, for a finger and a
                    // pointer; keys and screen readers have the button.
                    Builder(
                      builder: (context) => MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          excludeFromSemantics: true,
                          onTap: () =>
                              unawaited(_editPhoto(globalBoxOf(context))),
                          child: disc,
                        ),
                      ),
                    )
                  else
                    disc,
                  if (busy)
                    const Positioned(
                      left: -6,
                      top: -6,
                      width: size + 12,
                      height: size + 12,
                      child: IgnorePointer(
                        child: PaMoonRing(
                          key: ValueKey('account-photo-busy'),
                          busy: true,
                          inset: 1.5,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Semantics(
                // BUG-496: read on its own, not with the last line of the page.
                container: true,
                header: true,
                child: WholeWords(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.headlineSmall,
                ),
              ),
              if (note != null) ...[
                const SizedBox(height: 4),
                Semantics(
                  container: true,
                  child: Text(
                    note,
                    textAlign: TextAlign.center,
                    style: theme.bodyMedium?.copyWith(
                      color: KColors.textSecondary,
                    ),
                  ),
                ),
              ],
              if (ways.choose || ways.remove) ...[
                const SizedBox(height: 14),
                Builder(
                  builder: (context) => KButton(
                    key: const ValueKey('account-photo-edit'),
                    icon: ways.choose
                        ? Icons.photo_camera_outlined
                        : Icons.delete_outline_rounded,
                    label: !ways.choose
                        ? l.accountPhotoRemove
                        : ways.remove
                        ? l.accountPhotoChange
                        : l.accountPhotoChoose,
                    onPressed: busy
                        ? null
                        : () => unawaited(_editPhoto(globalBoxOf(context))),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  String _statusText(AppLocalizations l, AccountSubscription s) {
    final until = s.expiresAtMs == null
        ? null
        // With the year: a yearly one ends on the day it was bought.
        : DateFormat.yMMMd(Localizations.localeOf(context).toString())
              .format(DateTime.fromMillisecondsSinceEpoch(s.expiresAtMs!))
              .replaceAll(' ', '\u00a0');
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

/// What a subscription will give one day: not promised to who pays now.
const _notYet = {'ai', 'beta_channel', 'cosmetics', 'achievements'};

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
  switch (c.notSwitched) {
    case null:
      break;
    case SyncErrorCode.unavailable:
      return l.secretsNotSaved;
    default:
      return c.asked ? l.serverSyncErrorOther : l.detailActionFailed;
  }
  if (c.blocked == 'plus_required') return l.accountCloudSyncNeedsPlus;
  final s = c.state;
  if (c.step == AccountStep.waiting) return l.findDevicesNobody;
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
