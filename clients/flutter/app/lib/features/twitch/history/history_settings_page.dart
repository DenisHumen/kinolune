// SPDX-License-Identifier: MPL-2.0
//
// Settings of the chat history (TWI-053): keep the conversations or not,
// sync them, the chat of the last day and its limit, what all of it takes
// on this device, and deleting everything.

import 'dart:async';

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

import '../../../l10n/l10n.dart';
import '../../../screens/detail_sections.dart' show formatSize;
import '../../../services/app_services.dart';
import '../../../theme/kinolune_theme.dart';
import '../../../twitch/twitch_history.dart';
import '../../../widgets/k_overlays.dart';
import '../../../widgets/page_bar.dart';
import '../../../widgets/settings_tiles.dart';
import 'history_forget.dart';
import 'history_widgets.dart';

/// From this size on the page says that old conversations can go.
const kHistoryBig = 500 * 1000 * 1000;

/// Limits of the chat of the last day, MB; 0: off.
const kRecentLimits = [0, 128, 256, 512, 1024, 2048];

/// Opens the settings of the history; nothing without one.
Future<void> openTwitchHistorySettings(BuildContext context) async {
  if (Services.read(context).visibleHistory == null) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const TwitchHistorySettings()),
  );
}

class TwitchHistorySettings extends StatefulWidget {
  const TwitchHistorySettings({super.key});

  @override
  State<TwitchHistorySettings> createState() => _TwitchHistorySettingsState();
}

class _TwitchHistorySettingsState extends State<TwitchHistorySettings>
    with HistoryWatch {
  @override
  late TwitchHistory history;
  var _started = false;
  CoreHistoryStatus? _status;
  var _failed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    history = Services.read(context).visibleHistory!;
    unawaited(_load());
  }

  @override
  void historyChanged() => unawaited(_load());

  Future<void> _load() async {
    int? seen;
    try {
      await history.open();
      seen = history.revision;
      final s = await history.status();
      if (!mounted) return;
      setState(() {
        _status = s;
        _failed = false;
      });
    } catch (e) {
      debugPrint('Chat history: $e');
      seen = null;
      if (mounted) setState(() => _failed = true);
    }
    if (mounted) watchHistory(seen);
  }

  /// Runs a change of the settings and shows what became of it.
  Future<void> _change(Future<void> Function() f) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final failed = context.l10n.twitchHistoryNotSaved;
    try {
      await f();
    } catch (e) {
      debugPrint('Chat history: $e');
      messenger?.showSnackBar(SnackBar(content: Text(failed)));
    }
    await _load();
  }

  Future<void> _setKeep(bool keep) async {
    await _change(() => history.setKeep(keep));
    final s = _status;
    // Switched off: what is there stays until the user says otherwise.
    if (keep || !mounted || s == null || s.keep || s.lines == 0) return;
    final l = context.l10n;
    final delete = await showKDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('twitch-history-keep-off-dialog'),
        title: Text(l.twitchHistoryKeepOffTitle),
        content: Text(
          l.twitchHistoryKeepOffBody(l.twitchHistoryLines(s.lines)),
        ),
        actions: [
          TextButton(
            key: const ValueKey('twitch-history-keep-off-delete'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.twitchHistoryDelete),
          ),
          FilledButton(
            key: const ValueKey('twitch-history-keep-off-leave'),
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.twitchHistoryKeepOffLeave),
          ),
        ],
      ),
    );
    if (delete == true && mounted) await _deleteAll();
  }

  Future<void> _deleteAll() async {
    await confirmForget(
      context,
      history,
      CoreForgetScope.all,
      lines: _status?.lines ?? 0,
    );
    if (mounted) await _load();
  }

  String _limit(AppLocalizations l, int mb) => mb == 0
      ? l.twitchHistoryRecentOff
      : l.twitchHistoryRecentUpTo(
          mb < 1024 ? l.detailSizeMb('$mb') : l.detailSizeGb('${mb ~/ 1024}'),
        );

  /// Where the conversations are besides this device, in one line.
  String _syncLine(AppLocalizations l, CoreHistoryStatus s) {
    // Switched off, and the copy of before is still where it was.
    if (s.sync_ != true) return staysThere(l, s) ?? l.twitchHistorySyncHint;
    if (stillDeleting(s.cloud) || stillDeleting(s.folder)) {
      return deletedText(l, s);
    }
    if (s.cloud.error != null || s.folder.error != null) {
      return l.twitchHistorySyncProblem;
    }
    final last = [
      s.cloud.lastMs ?? 0,
      s.folder.lastMs ?? 0,
    ].reduce((a, b) => a > b ? a : b);
    if (last == 0) return l.twitchHistorySyncHint;
    final locale = Localizations.localeOf(context).toLanguageTag();
    return l.twitchHistorySyncLast(
      DateFormat.yMMMd(locale)
          .add_Hm()
          .format(DateTime.fromMillisecondsSinceEpoch(last)),
    );
  }

  /// Lines older than this are only on this device: they did not fit.
  DateTime? _onlyHere(CoreHistoryStatus s) {
    final ms = s.cloud.olderOnlyHereMs ?? s.folder.olderOnlyHereMs;
    return s.sync_ == true && ms != null
        ? DateTime.fromMillisecondsSinceEpoch(ms)
        : null;
  }

  List<Widget> _sections(BuildContext context, CoreHistoryStatus s) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final locale = Localizations.localeOf(context);
    final note = TextStyle(
      fontSize: d.type.caption,
      color: KColors.textSecondary,
    );
    Widget text(String t, Key key) => Padding(
      key: key,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Text(t, style: note),
    );
    final limits = {...kRecentLimits, s.recentMb}.toList()..sort();
    return [
      SettingsSection(
        title: l.twitchHistoryTitle,
        children: [
          SettingsSwitchTile(
            key: const ValueKey('twitch-history-keep'),
            icon: Icons.forum_outlined,
            title: l.twitchHistoryKeep,
            subtitle: l.twitchHistoryKeepHint,
            autofocus: d.isTv,
            value: s.keep,
            onChanged: (v) => unawaited(_setKeep(v)),
          ),
          SettingsSwitchTile(
            key: const ValueKey('twitch-history-sync'),
            icon: Icons.sync_rounded,
            title: l.twitchHistorySync,
            subtitle: _syncLine(l, s),
            // Who can read it is said last: never cut off.
            subtitleLines: 12,
            value: s.sync_ == true,
            onChanged: (v) => unawaited(_change(() => history.setSync(v))),
          ),
          if (_onlyHere(s) case final at?)
            text(
              l.twitchHistoryOnlyHere(
                DateFormat.yMMMMd(locale.toLanguageTag()).format(at),
              ),
              const ValueKey('twitch-history-only-here'),
            ),
          if (s.recordError != null)
            text(
              l.twitchHistoryRecordError,
              const ValueKey('twitch-history-record-error'),
            ),
        ],
      ),
      SettingsSection(
        title: l.twitchHistoryRecent,
        subtitle: l.twitchHistoryRecentAbout,
        children: [
          SettingsChoiceTile<int>(
            key: const ValueKey('twitch-history-recent'),
            icon: Icons.history_rounded,
            title: l.twitchHistoryRecentLimit,
            hint: l.twitchHistoryRecentLimitHint,
            value: s.recentMb,
            options: limits,
            label: (mb) => _limit(l, mb),
            onChanged: (mb) =>
                unawaited(_change(() => history.setRecentMb(mb))),
          ),
        ],
      ),
      SettingsSection(
        title: l.twitchHistorySpace,
        children: [
          Padding(
            key: const ValueKey('twitch-history-size'),
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SizeLine(
                  label: l.twitchHistoryTitle,
                  value:
                      '${formatSize(l, locale, s.bytes)}'
                      ' · ${l.twitchHistoryLines(s.lines)}',
                ),
                _SizeLine(
                  label: l.twitchHistoryRecent,
                  value: formatSize(l, locale, s.recentBytes),
                ),
              ],
            ),
          ),
          if (s.bytes >= kHistoryBig)
            text(l.twitchHistoryBig, const ValueKey('twitch-history-big')),
          SettingsTile(
            key: const ValueKey('twitch-history-delete-all'),
            icon: Icons.delete_outline_rounded,
            title: l.twitchHistoryDeleteAll,
            onTap: _deleteAll,
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final s = _status;
    return Scaffold(
      key: const ValueKey('twitch-history-settings-page'),
      appBar: kLargeTitleBar(
        context,
        l.twitchHistorySettings,
        centerTitle: false,
      ),
      body: s == null
          ? HistoryWait(
              failed: _failed,
              onRetry: () {
                setState(() => _failed = false);
                unawaited(_load());
              },
            )
          : ListView(
              padding: EdgeInsets.fromLTRB(
                d.pageInsets.left,
                8,
                d.pageInsets.right,
                d.bottomOf(context),
              ),
              children: [
                for (final section in _sections(context, s))
                  HistoryWidth(child: section),
              ],
            ),
    );
  }
}

/// «Conversations — 12 MB · 3,400 messages»; the value goes under the name
/// when they do not fit side by side.
class _SizeLine extends StatelessWidget {
  const _SizeLine({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: d.type.body, color: KColors.textPrimary),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: d.type.body,
              color: KColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}
