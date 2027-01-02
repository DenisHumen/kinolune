// SPDX-License-Identifier: MPL-2.0
//
// Settings → Trakt (SYNC-011): sign in with a code (with a QR code of the
// activation page, so it works on a TV), sync now, sign out; with advanced
// settings on, the user's own Trakt client id and secret.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/focusable.dart';
import '../widgets/qr_code.dart';
import '../widgets/k_window.dart';
import '../widgets/settings_field.dart';
import '../widgets/k_waiting.dart';
import '../widgets/settings_tiles.dart';
import '../theme/kinolune_theme.dart';
import 'trakt_link.dart';
import '../widgets/k_overlays.dart';
import '../widgets/waiting.dart' show WaitingQr;

/// The Trakt section of the settings; nothing without the Rust core.
class TraktSettingsSection extends StatefulWidget {
  const TraktSettingsSection({super.key});

  @override
  State<TraktSettingsSection> createState() => _TraktSettingsSectionState();
}

class _TraktSettingsSectionState extends State<TraktSettingsSection> {
  bool _syncing = false;

  void _say(String text) =>
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));

  Future<void> _sync(TraktLink trakt) async {
    final l = context.l10n;
    setState(() => _syncing = true);
    try {
      final r = await trakt.sync();
      _say(
        l.traktSyncDone(
          r.watchedImported,
          r.watchedExported,
          r.ratingsImported + r.ratingsExported,
        ),
      );
    } on TraktException catch (e) {
      _say(traktErrorText(l, e.code));
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final trakt = services.trakt;
    final l = context.l10n;
    if (trakt == null) return const SizedBox.shrink();
    // A build without a Trakt key: only for those who bring their own.
    if (!trakt.configured && !SettingsAdvancedScope.of(context)) {
      return const SizedBox.shrink();
    }
    return SettingsSection(
      key: const ValueKey('settings-section-trakt'),
      icon: Icons.sync_alt,
      title: 'Trakt', // l10n-ignore
      subtitle: l.traktNotEndorsed,
      children: [
        // BUG-626: without a key there is only the user's own app below.
        if (trakt.configured)
          ValueListenableBuilder<String?>(
            valueListenable: trakt.account,
            builder: (context, account, _) {
              if (account == null) {
                return SettingsTile(
                  key: const ValueKey('settings-trakt-sign-in'),
                  icon: Icons.login,
                  title: l.traktSignIn,
                  subtitle: l.traktSignInHint,
                  onTap: () async {
                    final name = await showTraktSignIn(context);
                    if (name != null && context.mounted) {
                      unawaited(_sync(trakt));
                    }
                  },
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsTile(
                    key: const ValueKey('settings-trakt-account'),
                    icon: Icons.account_circle_outlined,
                    title: account.isEmpty
                        ? l.traktSignedIn
                        : l.traktSignedInAs(account),
                    subtitle: l.traktWhatSyncs,
                    subtitleLines: 3,
                    leading: Icon(
                      Icons.account_circle_outlined,
                      size: 32,
                      color: KColors.textSecondary,
                    ),
                  ),
                  SettingsTile(
                    key: const ValueKey('settings-trakt-sync'),
                    icon: Icons.sync,
                    title: l.traktSyncNow,
                    trailing: _syncing
                        ? const KWaiting()
                        : const SizedBox.shrink(),
                    onTap: _syncing ? null : () => _sync(trakt),
                  ),
                  SettingsTile(
                    key: const ValueKey('settings-trakt-sign-out'),
                    icon: Icons.logout,
                    title: l.traktSignOut,
                    trailing: const SizedBox.shrink(),
                    onTap: () async {
                      try {
                        await trakt.signOut();
                      } on TraktException catch (e) {
                        _say(traktErrorText(l, e.code));
                      }
                    },
                  ),
                ],
              );
            },
          ),
        // Rare: behind «Дополнительно» of its group (or found by search).
        if (SettingsAdvancedScope.of(context))
          _OwnClient(trakt: trakt, onSaved: () => setState(() {})),
      ],
    );
  }
}

/// Text of a Trakt error code.
String traktErrorText(AppLocalizations l, String code) => switch (code) {
  'not_configured' => l.traktNotConfigured,
  'signed_out' => l.traktSignedOutError,
  'rate_limited' => l.traktRateLimited,
  'network' => l.traktNetworkError,
  'expired' => l.traktSignInExpired,
  'denied' => l.traktSignInDenied,
  _ => l.traktFailed,
};

/// The user's own Trakt app (advanced settings).
class _OwnClient extends StatefulWidget {
  const _OwnClient({required this.trakt, required this.onSaved});

  final TraktLink trakt;
  final VoidCallback onSaved;

  @override
  State<_OwnClient> createState() => _OwnClientState();
}

class _OwnClientState extends State<_OwnClient> {
  final _id = TextEditingController();
  final _secret = TextEditingController();

  /// A field may be kept while the page goes away.
  late AppLocalizations _l;
  ScaffoldMessengerState? _messenger;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _l = context.l10n;
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  void _say(String text) {
    final m = _messenger;
    if (m == null || !m.mounted) return;
    m
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  void dispose() {
    _id.dispose();
    _secret.dispose();
    super.dispose();
  }

  /// The id alone is enough (sign-in with a code needs no secret); a secret
  /// waits for its id; with both gone the built-in app is back.
  Future<bool> _keep() async {
    final id = _id.text.trim(), secret = _secret.text.trim();
    if (id.isEmpty && (secret.isNotEmpty || !widget.trakt.ownClient)) {
      return false;
    }
    return _set(id, secret);
  }

  Future<bool> _set(String id, String secret) async {
    try {
      await widget.trakt.setOwnClient(id, secret);
      // Another app: the account of the old one is not signed in there.
      _say(id.isEmpty ? _l.traktOwnClientRemoved : _l.traktOwnClientSaved);
      if (mounted) widget.onSaved();
      return true;
    } on TraktException catch (e) {
      _say(traktErrorText(_l, e.code));
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final own = widget.trakt.ownClient;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsTile(
          key: const ValueKey('settings-trakt-own-client'),
          icon: Icons.key_outlined,
          title: l.traktOwnClientTitle,
          subtitle: own ? l.traktOwnClientInUse : l.traktOwnClientHint,
          subtitleLines: 3,
          trailing: own
              ? KButton(
                  label: l.traktOwnClientReset,
                  onPressed: () {
                    _id.clear();
                    _secret.clear();
                    unawaited(_set('', ''));
                  },
                )
              : const SizedBox.shrink(),
        ),
        SettingsField(
          fieldKey: const ValueKey('settings-trakt-client-id'),
          label: l.traktOwnClientId,
          controller: _id,
          onSave: _keep,
        ),
        SettingsField(
          fieldKey: const ValueKey('settings-trakt-client-secret'),
          label: l.traktOwnClientSecret,
          controller: _secret,
          secret: true,
          onSave: _keep,
        ),
      ],
    );
  }
}

/// Device code sign-in: the code, a QR code of the activation page with
/// the code filled in, polling until the user confirms. Returns the user
/// name ('' if unknown) or null.
Future<String?> showTraktSignIn(BuildContext context) => showKDialog<String>(
  context: context,
  builder: (_) => const _SignInDialog(),
);

class _SignInDialog extends StatefulWidget {
  const _SignInDialog();

  @override
  State<_SignInDialog> createState() => _SignInDialogState();
}

class _SignInDialogState extends State<_SignInDialog> {
  TraktDeviceLogin? _login;
  String? _error;
  Timer? _timer;
  TraktLink? _trakt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    final trakt = _trakt = Services.read(context).trakt;
    if (trakt == null) return;
    try {
      final login = await trakt.startLogin();
      if (!mounted) return;
      setState(() => _login = login);
      _schedule(login.interval);
    } on TraktException catch (e) {
      if (mounted) setState(() => _error = e.code);
    }
  }

  void _schedule(Duration interval) {
    _timer?.cancel();
    _timer = Timer(interval, () => _poll(interval));
  }

  Future<void> _poll(Duration interval) async {
    final trakt = _trakt;
    if (trakt == null || !mounted) return;
    try {
      final name = await trakt.pollLogin();
      if (!mounted) return;
      if (name != null) {
        Navigator.of(context).pop(name);
        return;
      }
      _schedule(interval);
    } on TraktException catch (e) {
      if (!mounted) return;
      // A network hiccup: keep polling; an expired or refused code ends.
      if (e.code == 'network' || e.code == 'rate_limited') {
        _schedule(interval * 2);
      } else {
        setState(() => _error = e.code);
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _trakt?.cancelLogin();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final login = _login;
    final error = _error;
    return KWindow(
      key: const ValueKey('trakt-sign-in'),
      title: l.traktSignIn,
      message: error != null
          ? traktErrorText(l, error)
          : login == null
          ? null
          : l.traktSignInSteps(
              Uri.parse(login.verificationUrl).host +
                  Uri.parse(login.verificationUrl).path,
            ),
      actions: [
        KButton(
          label: l.commonCancel,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: error != null
          ? null
          : login == null
          ? WaitingQr(
              size: 168,
              style: Theme.of(context).textTheme.displayMedium,
            )
          : _code(context, login),
    );
  }

  /// The code is the one large thing of the window; on a low screen the QR
  /// code stands beside it.
  Widget _code(BuildContext context, TraktDeviceLogin login) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    final low = MediaQuery.sizeOf(context).height < 640;
    final code = FittedBox(
      child: SelectableText(
        login.userCode,
        key: const ValueKey('trakt-user-code'),
        style: theme.displayMedium?.copyWith(
          letterSpacing: 5,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    final qr = QrCodeView(
      data: login.qrUrl,
      size: low ? 140 : 168,
      opens: true,
    );
    final waiting = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const KWaiting(),
        const SizedBox(width: 10),
        Flexible(child: Text(l.traktSignInWaiting, style: theme.bodySmall)),
      ],
    );
    if (low) {
      return Row(
        children: [
          qr,
          const SizedBox(width: 24),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [code, const SizedBox(height: 16), waiting],
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        code,
        const SizedBox(height: 18),
        qr,
        const SizedBox(height: 16),
        waiting,
      ],
    );
  }
}
