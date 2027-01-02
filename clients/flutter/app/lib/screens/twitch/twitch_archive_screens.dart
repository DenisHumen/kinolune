// SPDX-License-Identifier: MPL-2.0
//
// TWI-019 (full builds only): the recordings and downloads library, the
// record rule of a favourite channel, and the storage settings (folders,
// quotas, file name templates, import). Everything goes through
// `TwitchArchive` (the core's queue, or FakeTwitchArchive in tests). The
// app opens these only under `AppFlavor.twitchArchive`, and never for a
// profile that hides the Streams section (UI-015).

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent, PaMotion;

import '../../errors/friendly_errors.dart';
import '../../l10n/l10n.dart';
import '../../platform/local_path.dart';
import '../../services/app_services.dart';
import '../../services/preferences.dart';
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_archive.dart';
import '../../twitch/twitch_downloads.dart';
import '../../widgets/cards.dart';
import '../../widgets/settings_tiles.dart';
import '../../widgets/undo_snack.dart';
import '../../widgets/glass_pill.dart' show FilterPill;
import '../../widgets/liquid_tabs.dart';
import 'twitch_archive_library_view.dart';
import 'twitch_saved_menu.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/calm_error.dart';
import '../../platform/folder_access.dart';
import '../../widgets/artwork.dart';
import '../../widgets/focusable.dart';
import '../../widgets/k_panel.dart';
import '../../widgets/k_window.dart';
import '../../widgets/named_field.dart';
import '../../widgets/thing_row.dart';
import 'stream_parts.dart';
import 'twitch_widgets.dart' show TwitchAvatar, TwitchRowTitle;

String archiveSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB']; // l10n-ignore
  var v = bytes.toDouble();
  var u = 0;
  while (v >= 1024 && u < units.length - 1) {
    v /= 1024;
    u++;
  }
  return '${v.toStringAsFixed(u == 0 ? 0 : 1)} ${units[u]}';
}

String archiveDuration(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  return h > 0
      ? '$h:$m:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}'
      : '$m:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';
}

/// [s] inside a sentence: «The last 10» → «the last 10», «1080p» stays.
String _inside(String s) =>
    s.isEmpty ? s : '${s[0].toLowerCase()}${s.substring(1)}';

// ------------------------------------------------------------ the library

enum _Tab { library, recordings, downloads }

/// Recordings (active ones with their indicators, then saved) and saved
/// downloads and imports.
class TwitchArchiveScreen extends StatefulWidget {
  const TwitchArchiveScreen({
    super.key,
    this.refresh = const Duration(seconds: 2),
  });

  final Duration refresh;

  @override
  State<TwitchArchiveScreen> createState() => _TwitchArchiveScreenState();
}

class _TwitchArchiveScreenState extends State<TwitchArchiveScreen> {
  _Tab _tab = _Tab.library;
  List<TwitchRecordingItem>? _jobs;
  List<TwitchSavedFile>? _saved;
  Timer? _timer;

  TwitchArchive? get _archive => Services.read(context).visibleArchive;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.refresh, (_) => unawaited(_load()));
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final a = _archive;
    if (a == null) return;
    final jobs = await a.recordings();
    final saved = await a.saved();
    if (mounted) {
      setState(() {
        _jobs = jobs;
        _saved = saved;
      });
    }
  }

  /// Recordings removed from the list while «Отменить» is offered
  /// (QA-015).
  final _removing = <int>{};

  Future<void> _control(TwitchRecordingItem j, TwitchDownloadAction a) async {
    final archive = _archive;
    if (a == TwitchDownloadAction.remove) {
      // At once, with «Отменить»; the job goes when the snack bar closes.
      final l = context.l10n;
      setState(() => _removing.add(j.jobId));
      final undone = await showUndoSnack(
        ScaffoldMessenger.maybeOf(context),
        message: l.twitchDownloadRemoved,
        undoLabel: l.commonUndo,
      );
      if (!undone) await archive?.controlRecording(j.jobId, a);
      if (!mounted) return;
      setState(() => _removing.remove(j.jobId));
    } else {
      await archive?.controlRecording(j.jobId, a);
    }
    await _load();
  }

  Future<void> _import() async {
    final result = await importTwitchFolder(context);
    if (result != null) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final jobs = (_jobs ?? const <TwitchRecordingItem>[])
        .where(
          (j) =>
              j.activity != RecordingActivity.done &&
              !_removing.contains(j.jobId),
        )
        .toList();
    final saved = _saved ?? const <TwitchSavedFile>[];
    final recordings = saved
        .where((f) => f.kind == TwitchSavedKind.recording)
        .toList();
    final downloads = saved
        .where((f) => f.kind != TwitchSavedKind.recording)
        .toList();
    final loaded = _saved != null;
    // A wide window does not pull a row and its buttons apart.
    Widget rows(List<Widget> children) => PageRows(children: children);
    return StreamPage(
      key: const ValueKey('twitch-archive-page'),
      title: l.twitchArchiveTitle,
      actions: [
        RowButton(
          key: const ValueKey('twitch-archive-import'),
          label: l.twitchArchiveImport,
          icon: Icons.drive_folder_upload_outlined,
          filled: true,
          onPressed: _import,
        ),
        RowButton(
          key: const ValueKey('twitch-archive-settings'),
          label: l.twitchArchiveStorage,
          icon: Icons.tune_rounded,
          filled: true,
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const TwitchArchiveSettingsScreen(),
            ),
          ),
        ),
      ],
      children: [
        ChipRow(
          children: [
            LiquidTabs(
              children: [
                for (final (tab, label) in [
                  (_Tab.library, l.twitchArchiveLibrary),
                  (_Tab.recordings, l.twitchArchiveRecordings),
                  (_Tab.downloads, l.twitchArchiveDownloads),
                ])
                  LiquidTab(
                    key: ValueKey('twitch-archive-tab-${tab.name}'),
                    label: label,
                    selected: _tab == tab,
                    onTap: () => setState(() => _tab = tab),
                  ),
              ],
            ),
          ],
        ),
        // TWI-026: streamer → game → parts.
        if (_tab == _Tab.library)
          TwitchArchiveLibraryView(files: saved, loaded: loaded)
        else if (!loaded)
          const RowShapes()
        else if (_tab == _Tab.recordings) ...[
          if (jobs.isNotEmpty)
            rows([
              RowsHeading(l.twitchArchiveNow),
              for (final j in jobs)
                _RecordingTile(item: j, onAction: (a) => _control(j, a)),
            ]),
          if (recordings.isEmpty && jobs.isEmpty)
            _Empty(l.twitchArchiveNoRecordings),
          if (recordings.isNotEmpty)
            rows([
              RowsHeading(l.twitchArchiveSaved),
              for (final f in recordings) _SavedTile(file: f),
            ]),
        ] else if (downloads.isEmpty)
          _Empty(l.twitchArchiveNoDownloads)
        else
          rows([for (final f in downloads) _SavedTile(file: f)]),
      ],
    );
  }
}

/// Nothing is kept yet: the moon and what will stand here.
class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => EmptyState(
    icon: Icons.video_library_outlined,
    picture: PaCrescent(size: KDensity.of(context).isTv ? 96 : 120),
    title: text,
  );
}

(IconData, String) _actionOf(
  AppLocalizations l,
  TwitchDownloadAction a,
) => switch (a) {
  TwitchDownloadAction.pause => (Icons.pause_rounded, l.twitchDownloadPause),
  TwitchDownloadAction.resume => (
    Icons.play_arrow_rounded,
    l.twitchDownloadResume,
  ),
  TwitchDownloadAction.cancel => (Icons.close_rounded, l.twitchDownloadCancel),
  TwitchDownloadAction.stop => (Icons.stop_rounded, l.twitchRecordingStop),
  TwitchDownloadAction.retry => (Icons.refresh_rounded, l.twitchDownloadRetry),
  TwitchDownloadAction.remove => (
    Icons.delete_outline_rounded,
    l.twitchDownloadRemove,
  ),
};

/// A recording on its way: the frame of the stream with the red dot that
/// breathes while it records; what it holds so far in words.
class _RecordingTile extends StatelessWidget {
  const _RecordingTile({required this.item, required this.onAction});

  final TwitchRecordingItem item;
  final void Function(TwitchDownloadAction) onAction;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final twitch = Services.of(context).twitch;
    final state = switch (item.activity) {
      RecordingActivity.active => l.twitchRecordingActive,
      RecordingActivity.paused =>
        item.state == TwitchDownloadState.waiting ||
                item.waitingFor ==
                    'resources' // l10n-ignore
            ? l.twitchRecordingWaiting
            : l.twitchRecordingPaused,
      RecordingActivity.done => l.twitchDownloadDone,
      RecordingActivity.failed => l.twitchDownloadFailed,
    };
    final active = item.activity == RecordingActivity.active;
    final login = item.login;
    final channel = login == null ? null : twitch.channelOf(login);
    final frame = channel == null
        ? null
        : twitch.liveOf(channel)?.preview(320, 180);
    final sign = switch (item.activity) {
      RecordingActivity.paused => Icons.pause_rounded,
      RecordingActivity.failed => Icons.priority_high_rounded,
      _ => Icons.radio_button_checked_rounded,
    };
    return ThingRow(
      key: ValueKey('twitch-recording-${item.jobId}'),
      picture: active
          ? _Recorded(frame: frame, seed: 'live-$login')
          : ThingPicture(
              icon: sign,
              url: frame,
              aspect: 16 / 9,
              seed: 'live-$login',
              waiting: true,
              tone: item.activity == RecordingActivity.failed
                  ? KColors.statusWarning
                  : null,
            ),
      title: channel?.displayName ?? login ?? item.userId,
      detailKey: ValueKey(
        'twitch-recording-${item.jobId}-${item.activity.name}',
      ),
      detail: [
        state,
        archiveDuration(item.media),
        if (item.bytesDone > 0) archiveSize(item.bytesDone),
        if (item.gaps > 0) l.twitchRecordingGaps(item.gaps),
        ?twitchJobTrouble(l, error: item.error),
      ].join(' · '),
      detailLines: 3,
      actions: [
        for (final a in item.actions)
          RowButton(
            key: ValueKey('twitch-recording-${item.jobId}-${a.name}'),
            icon: _actionOf(l, a).$1,
            label: _actionOf(l, a).$2,
            onPressed: () => onAction(a),
          ),
      ],
    );
  }
}

/// What is being recorded now, in small.
class _Recorded extends StatelessWidget {
  const _Recorded({required this.frame, required this.seed});

  final String? frame;
  final String seed;

  @override
  Widget build(BuildContext context) {
    final h = ThingPicture.heightOf(context);
    return SizedBox(
      width: h * 16 / 9,
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(
              KDensity.of(context).cardRadius * .5,
            ),
            child: Artwork(url: frame, seed: seed, style: ArtStyle.backdrop),
          ),
          Center(
            child: Container(
              width: h * .56,
              height: h * .56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: KColors.lens.withValues(alpha: .78),
              ),
              child: LiveDot(size: h * .24, breathing: true),
            ),
          ),
        ],
      ),
    );
  }
}

/// A saved stream: its cover, what it is and what is kept with it.
class _SavedTile extends StatelessWidget {
  const _SavedTile({required this.file});

  final TwitchSavedFile file;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final origin = switch (file.origin) {
      'import' => l.twitchArchiveOriginImport,
      'recording' => l.twitchArchiveOriginRecording,
      _ => l.twitchArchiveOriginDownload,
    };
    void play() => unawaited(playArchiveFile(context, file));
    void menu(Offset at) =>
        unawaited(showSavedFileMenu(context, file, position: at, onPlay: play));
    return ThingRow(
      key: ValueKey('twitch-saved-${file.assetId}'),
      picture: ThingPicture(
        icon: file.kind == TwitchSavedKind.recording
            ? Icons.radio_button_checked_rounded
            : file.kind == TwitchSavedKind.clip
            ? Icons.movie_creation_outlined
            : Icons.play_arrow_rounded,
        url: file.thumbnailPath,
        aspect: 16 / 9,
        seed: 'stream-${file.assetId}',
      ),
      title: file.title,
      detail: [
        file.channel,
        if (file.recordedAt case final t?)
          MaterialLocalizations.of(context).formatMediumDate(t.toLocal()),
        if (file.duration case final du?) archiveDuration(du),
        if (file.sizeBytes > 0) archiveSize(file.sizeBytes),
        origin,
        if (file.chapters > 0) l.twitchArchiveChapters(file.chapters),
        if (file.hasChat) l.twitchArchiveChat,
        if (file.hasAdsMarked) l.twitchArchiveAds,
      ].join(' · '),
      // TWI-028: plays offline with its chat, chapters and cover.
      onTap: play,
      // UI-063: the menu of the file.
      onMenu: menu,
      actions: [
        Builder(
          builder: (context) => RowButton(
            key: ValueKey('twitch-saved-menu-${file.assetId}'),
            label: l.commonMore,
            icon: Icons.more_horiz_rounded,
            onPressed: () => menu(_centreOf(context)),
          ),
        ),
      ],
    );
  }
}

/// The centre of [context]'s box, global.
Offset _centreOf(BuildContext context) {
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return Offset.zero;
  return box.localToGlobal(box.size.center(Offset.zero));
}

/// Asks for a folder and copies [file] there for TwitchDownloader: the
/// video, `<name>.json` with the chat, title, date and chapters, the cover
/// (TWI-028). [path] skips the folder picker (tests).
Future<TwitchExportResult?> exportForTwitchDownloader(
  BuildContext context,
  TwitchSavedFile file, {
  String? path,
}) async {
  final archive = Services.read(context).visibleArchive;
  if (archive == null) return null;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  var dir = path;
  if (dir == null) {
    try {
      dir = await FolderAccess.instance.pick(title: l.twitchArchiveExportPick);
    } catch (e) {
      debugPrint('Folder picker: $e');
    }
  }
  if (dir == null) return null;
  try {
    final r = await archive.exportForTwitchDownloader(file.assetId, dir);
    messenger?.showSnackBar(
      SnackBar(content: Text(l.twitchArchiveExportDone(r.folder))),
    );
    return r;
  } catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text(l.twitchArchiveExportError(errorTextOf(l, e)))),
    );
    return null;
  }
}

// ------------------------------------------------------------------ import

/// Asks for a folder and imports it; shows what happened. Null when the
/// user cancelled or nothing could be imported.
Future<TwitchImportResult?> importTwitchFolder(
  BuildContext context, {
  String? path,
}) async {
  final archive = Services.read(context).visibleArchive;
  if (archive == null) return null;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  var dir = path;
  if (dir == null) {
    try {
      dir = await FolderAccess.instance.pick(title: l.twitchArchiveImportPick);
    } catch (e) {
      debugPrint('Folder picker: $e');
    }
  }
  if (dir == null) return null;
  try {
    final r = await archive.importFolder(dir);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          l.twitchArchiveImportDone(
            r.added,
            r.duplicates + r.known,
            r.noUser + r.skipped,
            r.chapters,
          ),
        ),
      ),
    );
    return r;
  } catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text(l.twitchArchiveImportError(errorTextOf(l, e)))),
    );
    return null;
  }
}

// -------------------------------------------------------------- the rule

/// The ToS / personal-use warning (06 §2.7): once per device, before the
/// first rule is turned on. True when accepted.
Future<bool> confirmRecordWarning(BuildContext context) async {
  final services = Services.read(context);
  final prefs = services.preferences;
  if (await prefs.read(Preferences.twitchRecordWarningAccepted) == 'true') {
    return true;
  }
  if (!context.mounted) return false;
  final l = context.l10n;
  final ok = await showKDialog<bool>(
    context: context,
    builder: (context) => KWindow(
      key: const ValueKey('twitch-record-warning'),
      title: l.twitchRecordWarningTitle,
      message: l.twitchRecordWarningBody,
      actions: [
        KButton(
          autofocus: KDensity.of(context).isTv,
          onPressed: () => Navigator.of(context).pop(false),
          label: l.commonCancel,
        ),
        KButton(
          key: const ValueKey('twitch-record-warning-accept'),
          primary: true,
          onPressed: () => Navigator.of(context).pop(true),
          label: l.twitchRecordWarningAccept,
        ),
      ],
    ),
  );
  if (ok == true) {
    await prefs.write(Preferences.twitchRecordWarningAccepted, 'true');
    return true;
  }
  return false;
}

/// Auto-record of one favourite channel for the active profile: on/off,
/// categories, quality, keep N / X days, chat.
class TwitchRecordRuleScreen extends StatefulWidget {
  const TwitchRecordRuleScreen({
    super.key,
    required this.userId,
    required this.displayName,
    this.categories = const [],
  });

  final String userId;
  final String displayName;

  /// Categories seen on the channel `(game id, name)`: the filter's
  /// choices.
  final List<(String, String)> categories;

  @override
  State<TwitchRecordRuleScreen> createState() => _TwitchRecordRuleScreenState();
}

class _TwitchRecordRuleScreenState extends State<TwitchRecordRuleScreen> {
  TwitchRecordRule? _rule;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  Future<void> _load() async {
    final services = Services.read(context);
    final archive = services.visibleArchive;
    if (archive == null) return;
    final rules = await archive.rules(services.archiveProfileId);
    final existing = rules.where((r) => r.userId == widget.userId).firstOrNull;
    if (!mounted) return;
    setState(() {
      _saved = existing != null;
      _rule =
          existing ?? TwitchRecordRule(userId: widget.userId, enabled: false);
    });
  }

  Future<void> _update(TwitchRecordRule next) async {
    final services = Services.read(context);
    final archive = services.visibleArchive;
    if (archive == null) return;
    final turningOn = next.enabled && !(_rule?.enabled ?? false);
    if (turningOn && !await confirmRecordWarning(context)) return;
    setState(() => _rule = next);
    await archive.setRule(services.archiveProfileId, next);
    _saved = true;
    await services.refreshRecordingChannels();
  }

  /// At once, with «Отменить» that saves the rule back (QA-015).
  Future<void> _delete() async {
    final services = Services.read(context);
    final archive = services.visibleArchive;
    final profileId = services.archiveProfileId;
    final rule = _rule;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    await archive?.deleteRule(profileId, widget.userId);
    await services.refreshRecordingChannels();
    if (mounted) Navigator.of(context).maybePop();
    final undone = await showUndoSnack(
      messenger,
      message: l.twitchRuleDeleted,
      undoLabel: l.commonUndo,
    );
    if (undone && rule != null && archive != null) {
      await archive.setRule(profileId, rule);
      await services.refreshRecordingChannels();
    }
  }

  /// Another number than those of the menu; null: closed.
  Future<int?> _askNumber(String title, int? current) => showKDialog<int>(
    context: context,
    builder: (context) => _NumberDialog(title: title, current: current),
  );

  /// «the last 10», «for 14 days»: a few numbers, «all» and any other.
  Widget _number({
    required Key key,
    required String name,
    required int? value,
    required List<int> common,
    required String all,
    required String Function(int) label,
    required ValueChanged<int?> onPicked,
  }) {
    final l = context.l10n;
    // 0: all of them, -1: asks for a number.
    final numbers = {...common, ?value}.toList()..sort();
    return ChoicePill<int>(
      key: key,
      name: name,
      value: value ?? 0,
      choices: [
        for (final n in numbers) (value: n, label: label(n), key: null),
        (value: 0, label: all, key: null),
        (
          value: -1,
          label: l.twitchRuleOtherNumber,
          key: const ValueKey('twitch-rule-number-other'),
        ),
      ],
      onPicked: (n) async {
        if (n >= 0) return onPicked(n == 0 ? null : n);
        final asked = await _askNumber(name, value);
        if (asked != null) onPicked(asked == 0 ? null : asked);
      },
    );
  }

  /// The rule as one sentence; what can be changed in it is a chip.
  Widget _sentence(BuildContext context, TwitchRecordRule rule) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final style = Theme.of(context).textTheme.titleLarge
        ?.copyWith(fontWeight: FontWeight.w500, height: 1.3);
    const cut = '\u0001';
    final words = l
        .twitchRuleSentence(
          '$cut 0$cut',
          '$cut 1$cut',
          '$cut 2$cut',
          '$cut 3$cut',
        )
        .split(cut);
    final chips = <Widget>[
      ChoicePill<String>(
        key: const ValueKey('twitch-rule-quality'),
        name: l.twitchRuleQuality,
        value: rule.quality,
        choices: [
          for (final (i, q) in TwitchRecordRule.qualities.indexed)
            (
              value: q,
              label: _inside(_quality(l, q)),
              key: ValueKey('twitch-rule-quality-$i'),
            ),
        ],
        onPicked: (q) => _update(rule.copyWith(quality: q)),
      ),
      ChoicePill<bool>(
        key: const ValueKey('twitch-rule-chat'),
        name: l.twitchRuleChat,
        value: rule.withChat,
        choices: [
          (
            value: true,
            label: l.twitchRuleWithChat,
            key: const ValueKey('twitch-rule-chat-on'),
          ),
          (
            value: false,
            label: l.twitchRuleWithoutChat,
            key: const ValueKey('twitch-rule-chat-off'),
          ),
        ],
        onPicked: (v) => _update(rule.copyWith(withChat: v)),
      ),
      _number(
        key: const ValueKey('twitch-rule-keep-last'),
        name: l.twitchRuleKeepLast,
        value: rule.keepLast,
        common: const [1, 3, 5, 10, 25],
        all: l.twitchRuleKeepEvery,
        label: (n) => _inside(l.twitchRuleKeepLastValue(n)),
        onPicked: (n) => _update(rule.copyWith(keepLast: () => n)),
      ),
      _number(
        key: const ValueKey('twitch-rule-keep-days'),
        name: l.twitchRuleKeepDays,
        value: rule.keepDays,
        common: const [3, 7, 14, 30, 90],
        all: l.twitchRuleKeepForever,
        label: (n) => l.twitchRuleKeepDaysValue(n),
        onPicked: (n) => _update(rule.copyWith(keepDays: () => n)),
      ),
    ];
    Widget text(String word) => Text(word, style: style);
    final parts = <Widget>[];
    // A short word («for», «на») goes to the next line with its chip.
    String? before;
    for (final w in words) {
      if (int.tryParse(w) case final i? when w.startsWith(' ')) {
        final chip = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: chips[i],
        );
        parts.add(
          before == null
              ? chip
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    text(before),
                    Flexible(child: chip),
                  ],
                ),
        );
        before = null;
        continue;
      }
      final said = [
        for (final word in w.trim().split(' '))
          if (word.isNotEmpty) word,
      ];
      if (said.isNotEmpty && said.last.length <= 4) before = said.removeLast();
      parts.addAll(said.map(text));
    }
    if (before != null) parts.add(text(before));
    return FocusTraversalGroup(
      child: Wrap(
        spacing: 6,
        runSpacing: d.isTv ? 8 : 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: parts,
      ),
    );
  }

  String _quality(AppLocalizations l, String q) => switch (q) {
    'best' => l.twitchRuleQualityBest,
    'audio_only' => l.twitchRuleQualityAudio,
    _ => q,
  };

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final rule = _rule;
    final channel = Services.of(context).twitch.favorites
        .where((f) => f.userId == widget.userId)
        .firstOrNull;
    final twitch = Services.of(context).twitch;
    Widget pad(Widget child, {double bottom = 0}) => Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        0,
        d.pageInsets.right,
        bottom,
      ),
      child: child,
    );
    return StreamPage(
      key: ValueKey('twitch-rule-page-${widget.userId}'),
      title: l.twitchRuleTitle(widget.displayName),
      measure: 760,
      children: [
        if (rule == null)
          const RowShapes(rows: 2)
        else ...[
          pad(
            bottom: d.isTv ? 18 : 26,
            KPanel(
              borderRadius: BorderRadius.circular(d.panelRadius),
              padding: const EdgeInsets.all(6),
              child: SettingsSwitchTile(
                key: const ValueKey('twitch-rule-enabled'),
                icon: Icons.radio_button_checked_rounded,
                leading: channel == null
                    ? null
                    : TwitchAvatar(
                        channel: twitch.channelOf(channel.login),
                        size: 40,
                        dim: !rule.enabled,
                      ),
                title: l.twitchRuleAuto,
                subtitle: rule.enabled
                    ? l.twitchRuleOnHint
                    : l.twitchRuleOffHint,
                value: rule.enabled,
                onChanged: (v) => _update(rule.copyWith(enabled: v)),
              ),
            ),
          ),
          // Off: the words step back, they can still be changed.
          AnimatedOpacity(
            opacity: rule.enabled ? 1 : .5,
            duration: PaMotion.of(context).normal,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                pad(bottom: d.isTv ? 18 : 28, _sentence(context, rule)),
                TwitchRowTitle(l.twitchRuleCategories),
                pad(
                  bottom: 10,
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilterPill(
                        key: const ValueKey('twitch-rule-category-all'),
                        label: l.twitchRuleCategoriesAll,
                        selected: rule.categories == null,
                        onTap: () =>
                            _update(rule.copyWith(categories: () => null)),
                      ),
                      for (final (id, name) in widget.categories)
                        FilterPill(
                          key: ValueKey('twitch-rule-category-$id'),
                          label: name,
                          selected: rule.categories?.contains(id) ?? false,
                          onTap: () {
                            final next = {...?rule.categories};
                            if (!next.remove(id)) next.add(id);
                            _update(
                              rule.copyWith(
                                categories: () => next.isEmpty ? null : next,
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
                if (widget.categories.isEmpty)
                  pad(
                    bottom: 10,
                    Text(
                      l.twitchRuleCategoriesNone,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(color: KColors.textSecondary),
                    ),
                  ),
              ],
            ),
          ),
          if (_saved)
            pad(
              Padding(
                padding: const EdgeInsets.only(top: 22),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: KButton(
                    key: const ValueKey('twitch-rule-delete'),
                    destructive: true,
                    icon: Icons.delete_outline_rounded,
                    label: l.twitchRuleDelete,
                    onPressed: _delete,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------- settings

/// Folders and quotas of downloads and recordings, file name templates,
/// import.
class TwitchArchiveSettingsScreen extends StatefulWidget {
  const TwitchArchiveSettingsScreen({super.key});

  @override
  State<TwitchArchiveSettingsScreen> createState() =>
      _TwitchArchiveSettingsScreenState();
}

class _TwitchArchiveSettingsScreenState
    extends State<TwitchArchiveSettingsScreen> {
  TwitchArchiveSettings? _s;
  List<TwitchArchiveUsage> _usage = const [];
  final _folder = TextEditingController();
  final _vod = TextEditingController();
  final _live = TextEditingController();
  String? _error;
  (String, String)? _preview;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  @override
  void dispose() {
    _folder.dispose();
    _vod.dispose();
    _live.dispose();
    super.dispose();
  }

  TwitchArchive? get _archive => Services.read(context).visibleArchive;

  Future<void> _load() async {
    final a = _archive;
    if (a == null) return;
    final s = await a.settings();
    final usage = await a.usage();
    if (!mounted) return;
    _folder.text = s.folderTemplate;
    _vod.text = s.vodTemplate;
    _live.text = s.liveTemplate;
    setState(() {
      _s = s;
      _usage = usage;
    });
    _check();
  }

  void _check() {
    final a = _archive;
    if (a == null) return;
    try {
      final p = a.preview(_folder.text, _vod.text, _live.text);
      setState(() {
        _preview = p;
        _error = null;
      });
    } on TwitchTemplateError catch (e) {
      debugPrint('Archive template: $e');
      setState(() => _error = context.l10n.errorInvalid);
    }
  }

  Future<void> _save(TwitchArchiveSettings next) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await Services.read(context).saveArchiveSettings(next);
      setState(() => _s = next);
      final usage = await _archive?.usage();
      if (mounted && usage != null) setState(() => _usage = usage);
    } on TwitchTemplateError catch (e) {
      debugPrint('Archive template: $e');
      setState(() => _error = l.errorInvalid);
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text(l.twitchArchiveSaveError(errorTextOf(l, e)))),
      );
    }
  }

  Future<void> _pickDir(bool recordings) async {
    final s = _s;
    if (s == null) return;
    String? dir;
    try {
      dir = await FolderAccess.instance.pick(
        title: context.l10n.twitchArchiveFolderPick,
      );
    } catch (e) {
      debugPrint('Folder picker: $e');
    }
    if (dir == null) return;
    await _save(
      recordings
          ? s.copyWith(recordingsDir: dir)
          : s.copyWith(downloadsDir: dir),
    );
  }

  static const _gb = 1024 * 1024 * 1024;

  /// «Not more than …»: how much of the disk these files may take.
  Widget _quota(AppLocalizations l, TwitchArchiveSettings s, bool recordings) {
    final current = recordings ? s.recordingsQuotaBytes : s.downloadsQuotaBytes;
    return ChoicePill<int>(
      key: ValueKey('twitch-archive-quota-${recordings ? 'rec' : 'vod'}'),
      name: l.twitchArchiveQuota,
      value: (current ?? 0) ~/ _gb,
      choices: [
        for (final o in {
          0,
          50,
          100,
          250,
          500,
          1000,
          2000,
          (current ?? 0) ~/ _gb,
        }.toList()..sort())
          (
            value: o,
            label: o == 0 ? l.twitchArchiveQuotaNone : archiveSize(o * _gb),
            key: ValueKey('twitch-archive-quota-$o'),
          ),
      ],
      onPicked: (o) {
        final q = o == 0 ? null : o * _gb;
        unawaited(
          _save(
            recordings
                ? s.copyWith(recordingsQuotaBytes: () => q)
                : s.copyWith(downloadsQuotaBytes: () => q),
          ),
        );
      },
    );
  }

  /// How full the room for these files is; null: no limit is known.
  double? _full(bool recordings) {
    final u = _usage.where((u) => u.recordings == recordings).firstOrNull;
    final q = u?.quota;
    if (u == null || q == null || q <= 0) return null;
    return (u.used / q).clamp(0.0, 1.0);
  }

  String _usageText(AppLocalizations l, bool recordings) {
    final u = _usage.where((u) => u.recordings == recordings).firstOrNull;
    if (u == null) return '';
    final used = archiveSize(u.used);
    final free = u.available == null ? null : archiveSize(u.available!);
    return [
      l.twitchArchiveUsed(used),
      if (u.quota case final q?) l.twitchArchiveQuotaOf(archiveSize(q)),
      if (free != null) l.twitchArchiveFree(free),
      if (u.low) l.twitchArchiveLow,
    ].join(' · ');
  }

  Widget _templateField(String key, String label, TextEditingController c) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
        child: NamedField(
          name: label,
          controller: c,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: KColors.textSecondary),
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                key: ValueKey(key),
                controller: c,
                decoration: matteField(context),
                onChanged: (_) => _check(),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final s = _s;
    final theme = Theme.of(context);
    final pad = d.pageSides;
    return StreamPage(
      key: const ValueKey('twitch-archive-settings-page'),
      title: l.twitchArchiveStorage,
      measure: 860,
      children: [
        if (s == null)
          const RowShapes(rows: 3)
        else ...[
          for (final rec in [false, true])
            Padding(
              padding: EdgeInsets.only(
                left: d.pageInsets.left - 12,
                // The chip at the end has a body: it ends where the panel
                // below does.
                right: d.pageInsets.right,
              ),
              child: ThingRow(
                key: ValueKey('twitch-archive-dir-${rec ? 'rec' : 'vod'}'),
                // The ring is as full as the room for these files.
                picture: ThingPicture(
                  icon: rec
                      ? Icons.radio_button_checked_rounded
                      : Icons.arrow_downward_rounded,
                  progress: _full(rec),
                  size: d.isTv ? 56 : 54,
                ),
                title: rec
                    ? l.twitchArchiveRecordingsFolder
                    : l.twitchArchiveDownloadsFolder,
                detail:
                    '${displayLocalPath(rec ? s.recordingsDir : s.downloadsDir)}\n'
                    '${_usageText(l, rec)}',
                detailLines: 3,
                onTap: () => _pickDir(rec),
                actions: [_quota(l, s, rec)],
              ),
            ),
          SizedBox(height: d.isTv ? 16 : 24),
          Padding(
            padding: pad,
            child: SettingsSection(
              icon: Icons.drive_file_rename_outline,
              title: l.twitchArchiveNames,
              subtitle: l.twitchArchiveNamesSubtitle,
              children: [
                _templateField(
                  'twitch-archive-template-folder',
                  l.twitchArchiveTemplateFolder,
                  _folder,
                ),
                _templateField(
                  'twitch-archive-template-vod',
                  l.twitchArchiveTemplateVod,
                  _vod,
                ),
                _templateField(
                  'twitch-archive-template-live',
                  l.twitchArchiveTemplateLive,
                  _live,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: _error != null
                      ? CalmErrorText(
                          _error!,
                          textKey: const ValueKey(
                            'twitch-archive-template-error',
                          ),
                          style: theme.textTheme.bodySmall,
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.twitchArchiveTemplateHelp,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: KColors.textSecondary,
                              ),
                            ),
                            if (_preview case final p?) ...[
                              const SizedBox(height: 6),
                              Text(
                                p.$1,
                                key: const ValueKey(
                                  'twitch-archive-preview-vod',
                                ),
                                style: theme.textTheme.bodySmall,
                              ),
                              Text(p.$2, style: theme.textTheme.bodySmall),
                            ],
                          ],
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 12,
                    children: [
                      KButton(
                        key: const ValueKey('twitch-archive-template-save'),
                        primary: _error == null,
                        onPressed: _error != null
                            ? null
                            : () => _save(
                                s.copyWith(
                                  folderTemplate: _folder.text,
                                  vodTemplate: _vod.text,
                                  liveTemplate: _live.text,
                                ),
                              ),
                        label: l.commonSave,
                      ),
                      KButton(
                        key: const ValueKey('twitch-archive-template-reset'),
                        onPressed: () {
                          _folder.text = TwitchArchiveSettings.defaultFolder;
                          _vod.text = TwitchArchiveSettings.defaultVod;
                          _live.text = TwitchArchiveSettings.defaultLive;
                          _check();
                        },
                        label: l.twitchArchiveTemplateReset,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: pad,
            child: SettingsSection(
              icon: Icons.drive_folder_upload_outlined,
              title: l.twitchArchiveImport,
              subtitle: l.twitchArchiveImportSubtitle,
              children: [
                SettingsTile(
                  key: const ValueKey('twitch-archive-settings-import'),
                  icon: Icons.folder_open_outlined,
                  title: l.twitchArchiveImportPick,
                  onTap: () => importTwitchFolder(context),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Opens the recordings and downloads library.
Future<void> openTwitchArchive(BuildContext context) => Navigator.of(context)
    .push(MaterialPageRoute<void>(builder: (_) => const TwitchArchiveScreen()));

/// Opens the record rule of a favourite channel; the categories of its
/// recent VODs are the filter's choices.
Future<void> openTwitchRecordRule(
  BuildContext context, {
  required String userId,
  required String displayName,
  List<(String, String)> categories = const [],
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => TwitchRecordRuleScreen(
      userId: userId,
      displayName: displayName,
      categories: categories,
    ),
  ),
);

/// A positive number or empty ("keep all"); owns its controller so it
/// lives as long as the dialog's route.
class _NumberDialog extends StatefulWidget {
  const _NumberDialog({required this.title, this.current});

  final String title;
  final int? current;

  @override
  State<_NumberDialog> createState() => _NumberDialogState();
}

class _NumberDialogState extends State<_NumberDialog> {
  late final _controller = TextEditingController(
    text: widget.current?.toString() ?? '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KWindow(
      title: widget.title,
      maxWidth: 380,
      actions: [
        KButton(
          onPressed: () => Navigator.of(context).pop(),
          label: l.commonCancel,
        ),
        KButton(
          key: const ValueKey('twitch-rule-number-ok'),
          primary: true,
          // 0: all of them.
          onPressed: () =>
              Navigator.of(context)
                  .pop(math.max(0, int.tryParse(_controller.text.trim()) ?? 0)),
          label: l.commonSave,
        ),
      ],
      child: TextField(
        key: const ValueKey('twitch-rule-number'),
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: matteField(context, hint: l.twitchRuleKeepAllHint),
      ),
    );
  }
}
