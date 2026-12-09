// SPDX-License-Identifier: MPL-2.0
//
// «Аккаунт AniDB» in «Настройки → Сервер → <сервер>» (UI-064): the AniDB
// account of the user's own server (SRV-024, `GET/PUT/DELETE
// /api/v1/anidb`). With an account the server matches anime by the file
// hash; the password is kept only on the server (its encrypted secrets)
// and travels only over HTTPS, so the app never stores it. Shows the last
// run: how many files, confirmed, corrected, unknown, a pause AniDB asked
// for, an error.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'server_setup_screen.dart';
import '../widgets/k_overlays.dart';

/// `true` when [address] reaches the server over plain HTTP on another
/// machine: the server refuses the AniDB password there.
bool anidbNeedsHttps(String address) {
  final uri = Uri.tryParse(address);
  if (uri == null || uri.scheme == 'https') return false;
  final host = uri.host.toLowerCase();
  return !(host == 'localhost' || host == '127.0.0.1' || host == '::1');
}

class ServerAnidbSection extends StatefulWidget {
  const ServerAnidbSection({
    super.key,
    required this.session,
    this.revision = 0,
  });

  final ServerSession session;

  /// Bumped by the screen when the server says something changed: the
  /// section asks again (a run that just ended).
  final int revision;

  @override
  State<ServerAnidbSection> createState() => _ServerAnidbSectionState();
}

class _ServerAnidbSectionState extends State<ServerAnidbSection> {
  ServerAnidb? _anidb;
  bool _loaded = false;
  bool _unsupported = false;
  bool _busy = false;
  String? _error;

  final _user = TextEditingController();
  final _password = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(ServerAnidbSection old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision || old.session != widget.session) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final a = await widget.session.anidb();
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _anidb = a;
        _unsupported = a == null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _error = serverErrorText(context.l10n, e);
      });
    }
  }

  String _errorText(Object e) {
    final l = context.l10n;
    if (e is ServerAdminException) {
      switch (e.code) {
        case ServerErrorCode.forbidden
            when anidbNeedsHttps(widget.session.address) ||
                e.message.contains('HTTPS'): // l10n-ignore
          return l.ui064AnidbHttpsOnly;
        case ServerErrorCode.invalid:
          return l.ui064AnidbEmpty;
        default:
          break;
      }
    }
    return serverErrorText(l, e);
  }

  Future<void> _signIn() async {
    final user = _user.text.trim();
    final password = _password.text;
    if (user.isEmpty || password.isEmpty) {
      setState(() => _error = context.l10n.ui064AnidbEmpty);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final a = await widget.session.setAnidb(
        username: user,
        password: password,
      );
      _password.clear();
      if (mounted) setState(() => _anidb = a);
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    final l = context.l10n;
    final ok = await showKDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        content: Text(l.ui064AnidbSignOutConfirm),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('server-anidb-sign-out-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l.ui064AnidbSignOut),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.session.removeAnidb();
      if (mounted) setState(() => _anidb = const ServerAnidb());
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _when(DateTime t) {
    final m = MaterialLocalizations.of(context);
    final time = m.formatTimeOfDay(TimeOfDay.fromDateTime(t));
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return time;
    }
    return '${m.formatShortMonthDay(t)}, $time';
  }

  List<Widget> _run(ServerAnidbRun r, ThemeData theme) {
    final l = context.l10n;
    final small = theme.textTheme.bodySmall?.copyWith(
      color: KColors.textSecondary,
    );
    return [
      Text(
        l.ui064AnidbRun(r.files, r.confirmed, r.corrected, r.unknown),
        key: const ValueKey('server-anidb-run'),
        style: small,
      ),
      if (r.pausedUntil case final until? when until.isAfter(DateTime.now()))
        Text(
          l.ui064AnidbPaused(_when(until)),
          key: const ValueKey('server-anidb-paused'),
          style: small,
        ),
      if (r.error case final e? when e.isNotEmpty)
        Text(
          l.ui064AnidbRunError(e),
          key: const ValueKey('server-anidb-run-error'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final a = _anidb;
    final https = !anidbNeedsHttps(widget.session.address);
    final children = <Widget>[
      Text(l.ui064AnidbTitle, style: theme.textTheme.titleMedium),
      const SizedBox(height: 4),
      Text(
        l.ui064AnidbBody,
        style: theme.textTheme.bodySmall?.copyWith(
          color: KColors.textSecondary,
        ),
      ),
      const SizedBox(height: 12),
    ];
    if (!_loaded) {
      children.add(const LinearProgressIndicator());
    } else if (_unsupported) {
      children.add(
        Text(
          l.ui064AnidbUnsupported,
          key: const ValueKey('server-anidb-unsupported'),
          style: theme.textTheme.bodyMedium,
        ),
      );
    } else if (a != null && a.enabled) {
      children.addAll([
        Row(
          children: [
            const Icon(Icons.check_circle_outline),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l.ui064AnidbSignedIn(a.username ?? ''),
                key: const ValueKey('server-anidb-account'),
                style: theme.textTheme.bodyLarge,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (a.lastRun case final r?)
          ..._run(r, theme)
        else
          Text(
            l.ui064AnidbNoRun,
            key: const ValueKey('server-anidb-no-run'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
        if (a.unseenNotices > 0)
          Text(
            l.ui064AnidbNotices(a.unseenNotices),
            key: const ValueKey('server-anidb-notices'),
            style: theme.textTheme.bodySmall,
          ),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: KButton(
            key: const ValueKey('server-anidb-sign-out'),
            icon: Icons.logout,
            label: l.ui064AnidbSignOut,
            onPressed: _busy ? null : _signOut,
          ),
        ),
      ]);
    } else {
      children.addAll([
        if (!https)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              l.ui064AnidbHttpsOnly,
              key: const ValueKey('server-anidb-https-only'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
        TextField(
          key: const ValueKey('server-anidb-user'),
          controller: _user,
          enabled: !_busy && https,
          autocorrect: false,
          decoration: InputDecoration(labelText: l.ui064AnidbUser),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('server-anidb-password'),
          controller: _password,
          enabled: !_busy && https,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: l.ui064AnidbPassword),
          onSubmitted: (_) => _busy ? null : _signIn(),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: KButton(
            key: const ValueKey('server-anidb-sign-in'),
            icon: Icons.login,
            label: l.ui064AnidbSignIn,
            onPressed: _busy || !https ? null : _signIn,
          ),
        ),
      ]);
    }
    if (_error case final e?) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            e,
            key: const ValueKey('server-anidb-error'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ),
      );
    }
    return Padding(
      key: const ValueKey('server-anidb'),
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}
