// SPDX-License-Identifier: MPL-2.0
//
// «Запись эфиров Twitch» in «Настройки → Сервер → <сервер>» (SRV-016, full
// builds only): the user's own server records the broadcasts of the picked
// channels by itself (`/api/v1/twitch`). The owner signs the server in to
// Twitch with a code, as on a TV; the tokens stay on the server. A server
// without Twitch shows no section.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/external_links.dart';
import '../sources/server_admin.dart';
import '../theme/kinolune_theme.dart';
import '../twitch/twitch_archive.dart' show TwitchRecordRule;
import '../widgets/calm_error.dart';
import '../widgets/cards.dart' show PageTitle;
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/long_press_menu.dart' show confirmDestructive;
import '../widgets/thing_row.dart';
import '../widgets/work_page.dart' show WorkNotice;
import '../widgets/qr_code.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/undo_snack.dart';
import 'server_setup_screen.dart' show serverErrorText;
import 'twitch/twitch_archive_screens.dart' show confirmRecordWarning;

/// How often the dialog asks whether the code was typed.
const serverTwitchPoll = Duration(seconds: 3);

/// The login in what the user typed: `name`, `@name` or a twitch.tv link;
/// null when it cannot be one.
String? twitchLoginOf(String text) {
  var s = text.trim();
  final uri = Uri.tryParse(s.contains('://') ? s : 'https://$s');
  if (uri != null && uri.host.toLowerCase().endsWith('twitch.tv')) {
    s = uri.pathSegments.where((p) => p.isNotEmpty).firstOrNull ?? '';
  }
  if (s.startsWith('@')) s = s.substring(1);
  s = s.toLowerCase();
  return RegExp(r'^[a-z0-9_]{1,25}$').hasMatch(s) ? s : null;
}

/// Why the server does not record [login], in words.
String serverTwitchErrorText(AppLocalizations l, Object e, {String? login}) =>
    switch (e) {
      ServerAdminException(code: ServerErrorCode.notFound) when login != null =>
        l.serverTwitchNotFound(login),
      ServerAdminException(code: ServerErrorCode.conflict) =>
        l.serverTwitchNotSignedIn,
      ServerAdminException(code: ServerErrorCode.invalid) =>
        l.serverTwitchAddEmpty,
      _ => serverErrorText(l, e),
    };

/// Signs the server in to Twitch: true once it is.
Future<bool> showServerTwitchSignIn(
  BuildContext context,
  ServerSession session,
) async =>
    await showKForm<bool>(
      context: context,
      maxWidth: 480,
      builder: (_) => _SignInDialog(session: session),
    ) ??
    false;

class _SignInDialog extends StatefulWidget {
  const _SignInDialog({required this.session});

  final ServerSession session;

  @override
  State<_SignInDialog> createState() => _SignInDialogState();
}

class _SignInDialogState extends State<_SignInDialog> {
  ServerTwitchLogin? _login;
  String? _error;
  Timer? _timer;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final login = await widget.session.startTwitchLogin();
      if (!mounted) return;
      setState(() => _login = login);
      _timer = Timer.periodic(serverTwitchPoll, (_) => unawaited(_poll()));
    } catch (e) {
      if (mounted) setState(() => _error = serverErrorText(context.l10n, e));
    }
  }

  void _again() {
    _timer?.cancel();
    setState(() {
      _login = null;
      _error = null;
    });
    unawaited(_start());
  }

  Future<void> _poll() async {
    if (_asking) return;
    _asking = true;
    try {
      final t = await widget.session.twitch();
      if (!mounted || t == null) return;
      if (t.signedIn) {
        _timer?.cancel();
        Navigator.of(context).pop(true);
      } else if (t.pending == null) {
        _timer?.cancel();
        setState(() => _error = context.l10n.twitchSignInFailed);
      }
    } catch (_) {
      // The next round asks again.
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final login = _login;
    final error = _error;
    final tv = FormFactorScope.of(context) == FormFactor.tv;
    return FormWindow(
      key: const ValueKey('server-twitch-sign-in-dialog'),
      title: l.serverTwitchSignIn,
      onCancel: () => Navigator.of(context).pop(false),
      main: error != null
          ? FormAction(
              key: const ValueKey('server-twitch-again'),
              autofocus: true,
              icon: Icons.refresh_rounded,
              label: l.serverTwitchSignInAgain,
              onPressed: _again,
            )
          : login != null && !tv
          ? FormAction(
              key: const ValueKey('server-twitch-open'),
              icon: Icons.open_in_new_rounded,
              label: l.serverTwitchOpenPage,
              onPressed: () =>
                  unawaited(openExternalLink(Uri.parse(login.verificationUri))),
            )
          : null,
      children: [
        if (error != null)
          CalmErrorText(
            error,
            textKey: const ValueKey('server-twitch-sign-in-error'),
            style: theme.textTheme.bodyMedium,
          )
        else if (login == null)
          WaitingSign(icon: Icons.login_rounded, text: l.twitchSignInWaiting)
        else ...[
          Center(
            child: QrCodeView(
              data: login.verificationUri,
              size: 176,
              opens: true,
            ),
          ),
          const SizedBox(height: 18),
          WaitingCode(
            codeKey: const ValueKey('server-twitch-code'),
            code: login.userCode,
            how: l.twitchSignInSteps('twitch.tv/activate'), // l10n-ignore
            waiting: l.twitchSignInWaiting,
          ),
        ],
      ],
    );
  }
}

class ServerTwitchSection extends StatefulWidget {
  const ServerTwitchSection({
    super.key,
    required this.session,
    this.revision = 0,
  });

  final ServerSession session;

  /// Bumped by the screen when the server says something changed.
  final int revision;

  @override
  State<ServerTwitchSection> createState() => _ServerTwitchSectionState();
}

class _ServerTwitchSectionState extends State<ServerTwitchSection> {
  ServerTwitch? _twitch;
  List<ServerTwitchRule> _rules = const [];
  bool _busy = false;
  String? _error;
  final _channel = TextEditingController();

  ServerSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(ServerTwitchSection old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision || old.session != widget.session) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _channel.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final t = await _session.twitch();
      final rules = t != null && t.available
          ? await _session.twitchRules()
          : const <ServerTwitchRule>[];
      if (!mounted) return;
      // Rules of several profiles for one channel are one row.
      final byChannel = <String, ServerTwitchRule>{};
      for (final r in rules) {
        final known = byChannel[r.userId];
        if (known == null || (!known.rule.enabled && r.rule.enabled)) {
          byChannel[r.userId] = r;
        }
      }
      setState(() {
        _twitch = t;
        _rules = byChannel.values.toList();
      });
    } catch (_) {
      // The screen above says that the server does not answer.
    }
  }

  Future<void> _act(Future<void> Function() call, {String? login}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await call();
      await _load();
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = serverTwitchErrorText(context.l10n, e, login: login),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signIn() async {
    if (await showServerTwitchSignIn(context, _session)) await _load();
  }

  Future<void> _signOut() async {
    final l = context.l10n;
    final ok = await confirmDestructive(
      context,
      title: l.serverTwitchSignOut,
      message: l.serverTwitchSignOutConfirm,
      confirmLabel: l.serverTwitchSignOut,
      confirmKey: const ValueKey('server-twitch-sign-out-confirm'),
    );
    if (ok && mounted) await _act(_session.twitchSignOut);
  }

  Future<void> _add() async {
    final login = twitchLoginOf(_channel.text);
    if (login == null) {
      setState(() => _error = context.l10n.serverTwitchAddEmpty);
      return;
    }
    if (!await confirmRecordWarning(context) || !mounted) return;
    await _act(() async {
      await _session.setTwitchRule(login);
      _channel.clear();
    }, login: login);
  }

  Future<void> _open(ServerTwitchRule rule) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ServerTwitchRuleScreen(session: _session, rule: rule),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = _twitch;
    // No Twitch in this server: nothing to say about it.
    if (t == null || t.unavailableReason == 'not_in_this_build') {
      return const SizedBox.shrink();
    }
    final l = context.l10n;
    final theme = Theme.of(context);
    Widget words(String text, {Key? key}) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Text(text, key: key, style: rowDetailStyle(context)),
    );
    return Column(
      key: const ValueKey('server-twitch'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RowsHeading(l.serverTwitchTitle),
        words(l.serverTwitchBody),
        if (!t.available)
          WorkNotice(
            icon: Icons.block_rounded,
            text: t.unavailableReason == 'disabled'
                ? l.serverTwitchDisabled
                : l.serverTwitchNoClientId,
            textKey: const ValueKey('server-twitch-unavailable'),
          )
        else if (!t.signedIn)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('server-twitch-sign-in'),
                icon: Icons.login_rounded,
                label: l.serverTwitchSignIn,
                onPressed: _busy ? null : _signIn,
              ),
            ),
          )
        else ...[
          ThingRow(
            key: const ValueKey('server-twitch-account'),
            picture: const ThingPicture(icon: Icons.person_outline_rounded),
            title: l.serverTwitchSignedIn(t.login ?? ''),
            actions: [
              RowButton(
                key: const ValueKey('server-twitch-sign-out'),
                icon: Icons.logout_rounded,
                label: l.serverTwitchSignOut,
                onPressed: _busy ? null : _signOut,
              ),
            ],
          ),
          if (!t.recordingAllowed)
            WorkNotice(
              icon: Icons.warning_amber_rounded,
              tone: KColors.statusWarning,
              text: l.serverTwitchBlocked,
              textKey: const ValueKey('server-twitch-blocked'),
            ),
        ],
        if (t.available && (t.signedIn || _rules.isNotEmpty)) ...[
          FormHeading(l.serverTwitchChannels),
          if (_rules.isEmpty)
            words(
              l.serverTwitchNoChannels,
              key: const ValueKey('server-twitch-no-channels'),
            ),
          for (final r in _rules)
            ThingRow(
              key: ValueKey('server-twitch-rule-${r.userId}'),
              picture: ThingPicture(
                icon: Icons.fiber_manual_record_outlined,
                tone: r.rule.enabled ? null : KColors.textTertiary,
              ),
              title: r.name,
              detail: _summary(l, r.rule),
              trailing: const RowChevron(),
              onTap: () => unawaited(_open(r)),
            ),
        ],
        if (t.signedIn)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
            child: KField(
              fieldKey: const ValueKey('server-twitch-channel'),
              label: l.serverTwitchAddLabel,
              controller: _channel,
              enabled: !_busy,
              gap: 4,
              onSubmitted: (_) => _busy ? null : unawaited(_add()),
              trailing: KButton(
                key: const ValueKey('server-twitch-add'),
                icon: Icons.add_rounded,
                label: l.serverTwitchAdd,
                onPressed: _busy ? null : _add,
              ),
            ),
          ),
        if (_error case final e?)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: CalmErrorText(
              e,
              textKey: const ValueKey('server-twitch-error'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}

String _quality(AppLocalizations l, String q) => switch (q) {
  'best' => l.twitchRuleQualityBest,
  'audio_only' => l.twitchRuleQualityAudio,
  _ => q,
};

String _summary(AppLocalizations l, TwitchRecordRule r) => r.enabled
    ? [
        _quality(l, r.quality),
        if (r.keepDays case final d?) l.twitchRuleKeepDaysValue(d),
        if (r.keepLast case final n?) l.twitchRuleKeepLastValue(n),
      ].join(' · ')
    : l.twitchRuleOffHint;

/// How the server records one channel: quality, chat, how long it keeps
/// the recordings.
class ServerTwitchRuleScreen extends StatefulWidget {
  const ServerTwitchRuleScreen({
    super.key,
    required this.session,
    required this.rule,
  });

  final ServerSession session;
  final ServerTwitchRule rule;

  @override
  State<ServerTwitchRuleScreen> createState() => _ServerTwitchRuleScreenState();
}

class _ServerTwitchRuleScreenState extends State<ServerTwitchRuleScreen> {
  late TwitchRecordRule _rule = widget.rule.rule;
  String? _error;

  Future<void> _update(TwitchRecordRule next) async {
    final login = widget.rule.login;
    if (login == null) return;
    final before = _rule;
    setState(() {
      _rule = next;
      _error = null;
    });
    try {
      await widget.session.setTwitchRule(login, rule: next);
    } catch (e) {
      if (mounted) {
        setState(() {
          _rule = before;
          _error = serverTwitchErrorText(context.l10n, e, login: login);
        });
      }
    }
  }

  /// At once, with «Отменить» that records the channel again (QA-015).
  Future<void> _remove() async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final login = widget.rule.login;
    final rule = _rule;
    try {
      await widget.session.removeTwitchRule(widget.rule.userId);
    } catch (e) {
      if (mounted) setState(() => _error = serverTwitchErrorText(l, e));
      return;
    }
    if (mounted) unawaited(Navigator.of(context).maybePop());
    final undone = await showUndoSnack(
      messenger,
      message: l.serverTwitchRemoved(widget.rule.name),
      undoLabel: l.commonUndo,
    );
    if (undone && login != null) {
      try {
        await widget.session.setTwitchRule(login, rule: rule);
      } catch (e) {
        messenger?.showSnackBar(
          SnackBar(content: Text(serverTwitchErrorText(l, e, login: login))),
        );
      }
    }
  }

  static List<int?> _options(List<int> usual, int? current) => [
    ...({...usual, ?current}.toList()..sort()),
    null,
  ];

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final rule = _rule;
    final side = d.pageSides;
    return Scaffold(
      key: ValueKey('server-twitch-rule-page-${rule.userId}'),
      body: ListView(
        padding: EdgeInsets.only(bottom: d.bottomOf(context) + 24),
        children: [
          PageTitle(l.twitchRuleTitle(widget.rule.name)),
          // A channel known only by its id cannot be changed, only removed.
          if (widget.rule.login != null) ...[
            Padding(
              padding: side,
              child: SettingsSection(
                icon: Icons.radio_button_checked,
                title: l.serverTwitchTitle,
                children: [
                  SettingsChoiceTile<String>(
                    key: const ValueKey('server-twitch-rule-quality'),
                    icon: Icons.high_quality_outlined,
                    title: l.twitchRuleQuality,
                    value: rule.quality,
                    options: [
                      ...TwitchRecordRule.qualities,
                      if (!TwitchRecordRule.qualities.contains(rule.quality))
                        rule.quality,
                    ],
                    label: (q) => _quality(l, q),
                    onChanged: (q) => _update(rule.copyWith(quality: q)),
                  ),
                  SettingsSwitchTile(
                    key: const ValueKey('server-twitch-rule-chat'),
                    icon: Icons.chat_bubble_outline,
                    title: l.twitchRuleChat,
                    subtitle: l.twitchRuleChatSubtitle,
                    value: rule.withChat,
                    onChanged: (v) => _update(rule.copyWith(withChat: v)),
                  ),
                ],
              ),
            ),
            Padding(
              padding: side,
              child: SettingsSection(
                icon: Icons.auto_delete_outlined,
                title: l.twitchRuleRetention,
                subtitle: l.serverTwitchRetentionSubtitle,
                children: [
                  SettingsChoiceTile<int?>(
                    key: const ValueKey('server-twitch-rule-last'),
                    icon: Icons.filter_9_plus_outlined,
                    title: l.twitchRuleKeepLast,
                    value: rule.keepLast,
                    options: _options(const [3, 5, 10, 20, 50], rule.keepLast),
                    label: (n) => n == null
                        ? l.twitchRuleKeepAll
                        : l.twitchRuleKeepLastValue(n),
                    onChanged: (n) => _update(rule.copyWith(keepLast: () => n)),
                  ),
                  SettingsChoiceTile<int?>(
                    key: const ValueKey('server-twitch-rule-days'),
                    icon: Icons.calendar_month_outlined,
                    title: l.twitchRuleKeepDays,
                    value: rule.keepDays,
                    options: _options(const [7, 14, 30, 90], rule.keepDays),
                    label: (n) => n == null
                        ? l.twitchRuleKeepAll
                        : l.twitchRuleKeepDaysValue(n),
                    onChanged: (n) => _update(rule.copyWith(keepDays: () => n)),
                  ),
                ],
              ),
            ),
          ],
          if (_error case final e?)
            Padding(
              padding: side,
              child: CalmErrorText(
                e,
                textKey: const ValueKey('server-twitch-rule-error'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          Padding(
            padding: side + const EdgeInsets.symmetric(vertical: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('server-twitch-rule-remove'),
                destructive: true,
                icon: Icons.delete_outline_rounded,
                label: l.serverTwitchRemove,
                onPressed: _remove,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
