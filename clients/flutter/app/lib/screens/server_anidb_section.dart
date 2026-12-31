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
import '../widgets/form_window.dart';
import '../widgets/k_waiting.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart' show WorkNotice;
import '../widgets/calm_error.dart';
import '../widgets/format.dart';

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
    final ok = await confirmDestructive(
      context,
      title: l.ui064AnidbSignOut,
      message: l.ui064AnidbSignOutConfirm,
      confirmLabel: l.ui064AnidbSignOut,
      confirmKey: const ValueKey('server-anidb-sign-out-confirm'),
    );
    if (!ok || !mounted) return;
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
    final time = clockTimeOf(context, t);
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return time;
    }
    return '${m.formatShortMonthDay(t)}, $time';
  }

  List<Widget> _run(ServerAnidbRun r, ThemeData theme) {
    final l = context.l10n;
    final small = rowDetailStyle(context);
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
        CalmErrorText(
          l.ui064AnidbRunError(e),
          textKey: const ValueKey('server-anidb-run-error'),
          style: theme.textTheme.bodySmall,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final a = _anidb;
    final https = !anidbNeedsHttps(widget.session.address);
    Widget quiet(String text, {Key? key}) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Text(text, key: key, style: rowDetailStyle(context)),
    );
    final children = <Widget>[
      RowsHeading(l.ui064AnidbTitle),
      quiet(l.ui064AnidbBody),
    ];
    if (!_loaded) {
      children.add(
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: KWaiting(size: 32),
          ),
        ),
      );
    } else if (_unsupported) {
      children.add(
        WorkNotice(
          icon: Icons.info_outline_rounded,
          text: l.ui064AnidbUnsupported,
          textKey: const ValueKey('server-anidb-unsupported'),
        ),
      );
    } else if (a != null && a.enabled) {
      children.add(
        ThingRow(
          picture: const ThingPicture(icon: Icons.person_outline_rounded),
          title: l.ui064AnidbSignedIn(a.username ?? ''),
          below: Column(
            key: const ValueKey('server-anidb-account'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (a.lastRun case final r?)
                ..._run(r, theme)
              else
                Text(
                  l.ui064AnidbNoRun,
                  key: const ValueKey('server-anidb-no-run'),
                  style: rowDetailStyle(context),
                ),
              if (a.unseenNotices > 0)
                Text(
                  l.ui064AnidbNotices(a.unseenNotices),
                  key: const ValueKey('server-anidb-notices'),
                  style: rowDetailStyle(context),
                ),
            ],
          ),
          actions: [
            RowButton(
              key: const ValueKey('server-anidb-sign-out'),
              icon: Icons.logout_rounded,
              label: l.ui064AnidbSignOut,
              onPressed: _busy ? null : _signOut,
            ),
          ],
        ),
      );
    } else {
      children.addAll([
        if (!https)
          WorkNotice(
            icon: Icons.lock_open_rounded,
            tone: KColors.statusWarning,
            text: l.ui064AnidbHttpsOnly,
            textKey: const ValueKey('server-anidb-https-only'),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              KField(
                fieldKey: const ValueKey('server-anidb-user'),
                label: l.ui064AnidbUser,
                controller: _user,
                enabled: !_busy && https,
              ),
              KField(
                fieldKey: const ValueKey('server-anidb-password'),
                label: l.ui064AnidbPassword,
                controller: _password,
                enabled: !_busy && https,
                secret: true,
                gap: 14,
                onSubmitted: (_) => _busy ? null : _signIn(),
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: KButton(
                  key: const ValueKey('server-anidb-sign-in'),
                  icon: Icons.login_rounded,
                  label: l.ui064AnidbSignIn,
                  onPressed: _busy || !https ? null : _signIn,
                ),
              ),
            ],
          ),
        ),
      ]);
    }
    if (_error case final e?) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
          child: CalmErrorText(
            e,
            textKey: const ValueKey('server-anidb-error'),
            style: theme.textTheme.bodyMedium,
          ),
        ),
      );
    }
    return Column(
      key: const ValueKey('server-anidb'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
