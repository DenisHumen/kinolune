// SPDX-License-Identifier: MPL-2.0
//
// TWI-026: the «Медиатека» tab of the Twitch archive — saved streams as a
// library, streamer → game → parts ([TwitchArchiveLibrary]).
//
// - Every streamer is a heading with a row of playthroughs (box art,
//   «Прохождение X», the number of parts, where the user is). The row is
//   the UI-055 episode row: ‹ › on desktop, swipe on a phone, ←/→ on a TV.
// - Search (streamer, game, title, date) and filters by streamer, game and
//   a day of the stream calendar turn the shelves into a list of the parts
//   found, each with its playthrough and part number.
// - A playthrough opens its page: the parts in date order as a row that
//   opens on the part to watch next, «Продолжить · часть N». A part plays
//   from where it was left, else where its game starts (TWI-027), and «Далее»
//   at its end is the next part.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent;

import '../../integration/library.dart' show Progress;
import '../../integration/player.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../shell/film_route.dart' show FilmOrigin, filmRoute;
import '../../theme/kinolune_theme.dart';
import '../../twitch/twitch_archive.dart';
import '../../twitch/twitch_archive_library.dart';
import '../../twitch/twitch_models.dart' show twitchBoxArtTemplate, twitchImage;
import '../../twitch/twitch_source_pick.dart' show twitchLinkedResume;
import '../../widgets/artwork.dart';
import '../../widgets/focusable.dart';
import '../episode_row.dart';
import '../../widgets/glass_pill.dart' show FilterPill;
import '../playback.dart' show ProgressWriter;
import '../video_opening.dart';
import 'twitch_archive_screens.dart' show archiveDuration;
import 'twitch_saved_menu.dart';
import 'twitch_saved_player.dart';
import '../../widgets/cards.dart' show EmptyState, KProgressBar;
import '../../widgets/k_overlays.dart';
import '../../widgets/k_window.dart';
import '../../widgets/thing_row.dart';
import 'stream_parts.dart';
import 'twitch_widgets.dart' show CoverHead;
import '../../widgets/named_field.dart';

/// The title of a playthrough: «Прохождение X», «Прохождение X (2)».
String playthroughTitle(AppLocalizations l, TwitchPlaythrough p) {
  final game = p.gameName ?? l.twitchArchiveUnknownGame(p.gameId);
  return p.run > 1
      ? l.twitchArchivePlaythroughRun(game, p.run)
      : l.twitchArchivePlaythrough(game);
}

String _day(BuildContext context, DateTime? t) => t == null
    ? ''
    : MaterialLocalizations.of(context).formatMediumDate(t.toLocal());

/// Loads the progress of [files] by [TwitchSavedFile.progressKey].
Future<Map<String, Progress>> loadArchiveProgress(
  AppServices services,
  Iterable<TwitchSavedFile> files,
) async {
  final keys = {for (final f in files) ?f.progressKey};
  final out = <String, Progress>{};
  await Future.wait([
    for (final k in keys)
      services.library.progress(k).then((p) {
        if (p != null) out[k] = p;
      }, onError: (_) {}),
  ]);
  return out;
}

/// The «Медиатека» tab.
class TwitchArchiveLibraryView extends StatefulWidget {
  const TwitchArchiveLibraryView({
    super.key,
    required this.files,
    this.loaded = true,
  });

  /// Every saved file (any kind; clips are left out).
  final List<TwitchSavedFile> files;
  final bool loaded;

  @override
  State<TwitchArchiveLibraryView> createState() =>
      _TwitchArchiveLibraryViewState();
}

class _TwitchArchiveLibraryViewState extends State<TwitchArchiveLibraryView> {
  TwitchArchiveLibrary _lib = TwitchArchiveLibrary.empty;
  TwitchArchiveFilter _filter = const TwitchArchiveFilter();
  Map<String, Progress> _progress = const {};
  final _search = TextEditingController();
  List<TwitchSavedFile>? _built;

  @override
  void initState() {
    super.initState();
    _rebuild();
  }

  @override
  void didUpdateWidget(TwitchArchiveLibraryView old) {
    super.didUpdateWidget(old);
    _rebuild();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Regroups when the files changed (the archive polls every few seconds).
  void _rebuild() {
    final files = widget.files;
    final prev = _built;
    if (prev != null &&
        prev.length == files.length &&
        Iterable<int>.generate(files.length).every(
          (i) =>
              prev[i].assetId == files[i].assetId &&
              prev[i].games.length == files[i].games.length,
        )) {
      return;
    }
    _built = files;
    _lib = TwitchArchiveLibrary.build(files);
    unawaited(_loadProgress());
  }

  Future<void> _loadProgress() async {
    final p = await loadArchiveProgress(Services.read(context), widget.files);
    if (mounted) setState(() => _progress = p);
  }

  Future<void> _open(TwitchPlaythrough p) async {
    await openTwitchPlaythrough(context, p);
    await _loadProgress();
  }

  Future<void> _pickDay() async {
    final days = _lib.days;
    if (days.isEmpty) return;
    final day = await showArchiveCalendar(context, days, selected: _filter.day);
    if (day != null && mounted) {
      setState(() => _filter = _filter.copyWith(day: () => day));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final pad = d.pageSides;
    final lib = _lib;
    final f = _filter;
    if (!widget.loaded) return const StreamShapes(aspect: 3 / 4, width: 160);
    if (lib.streamers.isEmpty) {
      return EmptyState(
        key: const ValueKey('twitch-archive-library-empty'),
        icon: Icons.video_library_outlined,
        picture: PaCrescent(size: d.isTv ? 96 : 120),
        title: l.twitchArchiveEmptyLibrary,
      );
    }
    final games = lib.games(userId: f.userId);
    final day = f.day;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: pad,
          child: Row(
            children: [
              Expanded(
                child: NamedField(
                  name: l.twitchArchiveSearchHint,
                  controller: _search,
                  child: TextField(
                    autocorrect: false,
                    key: const ValueKey('twitch-archive-search'),
                    controller: _search,
                    decoration: searchDecoration(
                      hintText: l.twitchArchiveSearchHint,
                      prefixIcon: const Icon(Icons.search_rounded),
                      isDense: true,
                    ),
                    onChanged: (q) =>
                        setState(() => _filter = _filter.copyWith(query: q)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              RowButton(
                key: const ValueKey('twitch-archive-calendar'),
                label: l.twitchArchiveCalendar,
                icon: Icons.calendar_month_outlined,
                filled: true,
                onPressed: _pickDay,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // One row of chips: whose, which game, which day.
        if (lib.streamers.length > 1 || games.length > 1 || day != null)
          ChipRow(
            children: [
              if (day != null)
                FilterPill(
                  key: const ValueKey('twitch-archive-day-chip'),
                  label: _day(context, day),
                  icon: Icons.close_rounded,
                  selected: true,
                  onTap: () => setState(
                    () => _filter = _filter.copyWith(day: () => null),
                  ),
                ),
              if (lib.streamers.length > 1)
                ChoicePill<String?>(
                  key: const ValueKey('twitch-archive-streamer'),
                  name: l.twitchTabChannels,
                  value: f.userId,
                  choices: [
                    (
                      value: null,
                      label: l.twitchArchiveAllStreamers,
                      key: const ValueKey('twitch-archive-streamer-all'),
                    ),
                    for (final s in lib.streamers)
                      (
                        value: s.userId,
                        label: s.channel,
                        key: ValueKey('twitch-archive-streamer-${s.userId}'),
                      ),
                  ],
                  onPicked: (id) => setState(
                    () => _filter = _filter.copyWith(
                      userId: () => id,
                      gameId: () => null,
                    ),
                  ),
                ),
              if (games.length > 1)
                ChoicePill<String?>(
                  key: const ValueKey('twitch-archive-game'),
                  name: l.twitchCategories,
                  value: f.gameId,
                  choices: [
                    (
                      value: null,
                      label: l.twitchArchiveAllGames,
                      key: const ValueKey('twitch-archive-game-all'),
                    ),
                    for (final (id, name) in games)
                      (
                        value: id,
                        label: name ?? l.twitchArchiveUnknownGame(id),
                        key: ValueKey('twitch-archive-game-$id'),
                      ),
                  ],
                  onPicked: (id) => setState(
                    () => _filter = _filter.copyWith(gameId: () => id),
                  ),
                ),
            ],
          ),
        const SizedBox(height: 4),
        if (f.query.trim().isNotEmpty || f.day != null || f.gameId != null)
          ..._results(context, lib.search(f))
        else
          for (final s in lib.streamers)
            if (f.userId == null || f.userId == s.userId) ..._shelf(context, s),
      ],
    );
  }

  List<Widget> _results(
    BuildContext context,
    ({
      List<(TwitchPlaythrough, TwitchArchivePart)> parts,
      List<TwitchSavedFile> other,
    })
    r,
  ) {
    final l = context.l10n;
    if (r.parts.isEmpty && r.other.isEmpty) {
      return [
        StreamNote(
          key: const ValueKey('twitch-archive-no-matches'),
          text: l.twitchArchiveNoMatches,
        ),
      ];
    }
    return [
      for (final (run, part) in r.parts)
        _PartTile(
          key: ValueKey('twitch-archive-result-${part.file.assetId}'),
          title: playthroughTitle(l, run),
          subtitle: [
            l.twitchArchivePartOf(part.number, run.parts.length),
            run.channel,
            _day(context, part.file.recordedAt),
          ].where((s) => s.isNotEmpty).join(' · '),
          progress: _progress[part.file.progressKey],
          art: run.boxArtUrl ?? twitchBoxArtTemplate(run.gameId),
          seed: 'category-${run.gameId}',
          onTap: () => _playPart(run, part),
          onMenu: (at) => showSavedFileMenu(
            context,
            part.file,
            position: at,
            progress: _progress[part.file.progressKey],
            onPlay: () => _playPart(run, part),
          ),
        ),
      for (final file in r.other) _otherTile(context, file),
    ];
  }

  Widget _otherTile(BuildContext context, TwitchSavedFile file) => _PartTile(
    key: ValueKey('twitch-archive-result-${file.assetId}'),
    title: file.title,
    subtitle: [
      file.channel,
      _day(context, file.recordedAt),
      if (file.duration case final du?) archiveDuration(du),
    ].where((s) => s.isNotEmpty).join(' · '),
    progress: _progress[file.progressKey],
    // TWI-028: the cover saved beside the video (a local path).
    art: file.thumbnailPath,
    seed: 'stream-${file.assetId}',
    onTap: () => _playOther(file),
    onMenu: (at) => showSavedFileMenu(
      context,
      file,
      position: at,
      progress: _progress[file.progressKey],
      onPlay: () => _playOther(file),
    ),
  );

  Future<void> _playPart(TwitchPlaythrough run, TwitchArchivePart part) async {
    await playArchivePart(
      context,
      run,
      run.parts.indexOf(part),
      progress: _progress[part.file.progressKey],
    );
    await _loadProgress();
  }

  Future<void> _playOther(TwitchSavedFile file) async {
    await playArchiveFile(context, file, progress: _progress[file.progressKey]);
    await _loadProgress();
  }

  List<Widget> _shelf(BuildContext context, TwitchArchiveStreamer s) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final width = d.isTv ? 180.0 : (d.isPhone ? 132.0 : 160.0);
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return [
      Padding(
        key: ValueKey('twitch-archive-shelf-${s.userId}'),
        padding: EdgeInsets.fromLTRB(
          d.pageInsets.left,
          16,
          d.pageInsets.right,
          8,
        ),
        child: Text(s.channel, style: theme.textTheme.titleLarge),
      ),
      if (s.playthroughs.isNotEmpty)
        EpisodeRow(
          key: ValueKey('twitch-archive-row-${s.userId}'),
          count: s.playthroughs.length,
          cardWidth: width,
          cardHeight: width * 4 / 3 + 64 * textScale,
          itemBuilder: (context, i, node) {
            final p = s.playthroughs[i];
            final next = nextPartIndex(p.parts, _progress);
            final started = p.parts.any(
              (x) => _progress.containsKey(x.file.progressKey),
            );
            return _PlaythroughCard(
              key: ValueKey('twitch-playthrough-${p.id}'),
              focusNode: node,
              playthrough: p,
              width: width,
              status: started
                  ? l.twitchArchivePartOf(next + 1, p.parts.length)
                  : l.twitchArchiveParts(p.parts.length),
              onTap: () => _open(p),
            );
          },
        ),
      if (s.other.isNotEmpty) ...[
        Padding(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            12,
            d.pageInsets.right,
            4,
          ),
          child: Text(
            l.twitchArchiveOtherStreams,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
        ),
        for (final f in s.other) _otherTile(context, f),
      ],
    ];
  }
}

/// A playthrough on a streamer's shelf: box art, title, parts.
class _PlaythroughCard extends StatelessWidget {
  const _PlaythroughCard({
    super.key,
    required this.playthrough,
    required this.width,
    required this.status,
    required this.onTap,
    this.focusNode,
  });

  final TwitchPlaythrough playthrough;
  final double width;
  final String status;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final p = playthrough;
    final title = playthroughTitle(l, p);
    // The page grows out of the cover.
    BuildContext? picture;
    Widget cover() => Artwork(
      url: twitchImage(p.boxArtUrl ?? twitchBoxArtTemplate(p.gameId), 285, 380),
      seed: 'category-${p.gameId}',
      style: ArtStyle.poster,
    );
    void open() {
      FilmOrigin.mark(
        picture,
        _originOf(p),
        radius: KDensity.of(context).cardRadius,
        art: (_) => cover(),
      );
      onTap();
    }

    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KFocusable(
            focusNode: focusNode,
            onActivate: open,
            lift: true,
            semanticLabel: '$title, $status',
            builder: (context, focused) {
              picture = context;
              return AspectRatio(aspectRatio: 3 / 4, child: cover());
            },
          ),
          const SizedBox(height: 6),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: open,
            excludeFromSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                Text(
                  status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A found part or a stream without a game: a line with a progress bar.
class _PartTile extends StatelessWidget {
  const _PartTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.progress,
    required this.art,
    required this.seed,
    required this.onTap,
    this.onMenu,
  });

  final String title;
  final String subtitle;
  final Progress? progress;
  final String? art;
  final String seed;
  final VoidCallback onTap;

  /// UI-063: the menu of the saved file, at the gesture (global).
  final ValueChanged<Offset>? onMenu;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final p = progress;
    final started = p != null && !p.watched && p.durationMs > 0;
    // A cover of a game stands, a frame of a stream lies.
    final frame = seed.startsWith('stream-');
    return Padding(
      padding: EdgeInsets.only(
        left: d.pageInsets.left - 12,
        right: d.pageInsets.right - 12,
      ),
      child: ThingRow(
        picture: ThingPicture(
          icon: p?.watched ?? false
              ? Icons.check_rounded
              : Icons.play_arrow_rounded,
          url: twitchImage(art, frame ? 320 : 90, frame ? 180 : 120),
          aspect: frame ? 16 / 9 : 3 / 4,
          seed: seed,
          size: frame ? null : 56,
          // Watched to here.
          progress: started
              ? (p.positionMs / p.durationMs).clamp(0.0, 1.0)
              : null,
          dim: p?.watched ?? false,
        ),
        title: title,
        detail: subtitle,
        semanticLabel: '$title, $subtitle',
        onTap: onTap,
        onMenu: onMenu,
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.progress});

  final Progress progress;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final v = p.watched
        ? 1.0
        : p.durationMs <= 0
        ? 0.0
        : (p.positionMs / p.durationMs).clamp(0.0, 1.0);
    return KProgressBar(value: v);
  }
}

// ------------------------------------------------------------ calendar

/// The stream calendar: only days with a saved stream can be picked.
Future<DateTime?> showArchiveCalendar(
  BuildContext context,
  Set<DateTime> days, {
  DateTime? selected,
}) {
  final sorted = days.toList()..sort();
  final initial = selected != null && days.contains(selected)
      ? selected
      : sorted.last;
  return showKDialog<DateTime>(
    context: context,
    builder: (context) => KWindow(
      key: const ValueKey('twitch-archive-calendar-dialog'),
      title: context.l10n.twitchArchiveCalendar,
      maxWidth: 400,
      actions: [
        KButton(
          onPressed: () => Navigator.of(context).pop(),
          label: context.l10n.commonCancel,
        ),
      ],
      child: SizedBox(
        height: 330,
        child: CalendarDatePicker(
          initialDate: initial,
          firstDate: DateTime(sorted.first.year, sorted.first.month),
          lastDate: DateTime(sorted.last.year, sorted.last.month + 1, 0),
          selectableDayPredicate: (d) =>
              days.contains(DateTime(d.year, d.month, d.day)),
          onDateChanged: (d) =>
              Navigator.of(context).pop(DateTime(d.year, d.month, d.day)),
        ),
      ),
    ),
  );
}

// ------------------------------------------------------------ playthrough

String _originOf(TwitchPlaythrough p) => 'twitch-playthrough-${p.id}';

/// The page of [playthrough], out of its cover when that was activated.
Future<void> openTwitchPlaythrough(
  BuildContext context,
  TwitchPlaythrough playthrough,
) => Navigator.of(context).push(
  filmRoute(
    context,
    _originOf(playthrough),
    (_) => TwitchPlaythroughScreen(playthrough: playthrough),
  ),
);

/// A playthrough: its parts in order, «Продолжить · часть N».
class TwitchPlaythroughScreen extends StatefulWidget {
  const TwitchPlaythroughScreen({super.key, required this.playthrough});

  final TwitchPlaythrough playthrough;

  @override
  State<TwitchPlaythroughScreen> createState() =>
      _TwitchPlaythroughScreenState();
}

class _TwitchPlaythroughScreenState extends State<TwitchPlaythroughScreen> {
  Map<String, Progress>? _progress;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  Future<void> _load() async {
    final p = await loadArchiveProgress(Services.read(context), [
      for (final x in widget.playthrough.parts) x.file,
    ]);
    if (mounted) setState(() => _progress = p);
  }

  Future<void> _play(int index) async {
    final run = widget.playthrough;
    await playArchivePart(
      context,
      run,
      index,
      progress: _progress?[run.parts[index].file.progressKey],
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final run = widget.playthrough;
    final progress = _progress ?? const <String, Progress>{};
    final next = nextPartIndex(run.parts, progress);
    final started = progress.isNotEmpty;
    final range = [
      _day(context, run.firstAt),
      if (run.parts.length > 1) _day(context, run.lastAt),
    ].where((s) => s.isNotEmpty).join(' – ');
    final cardWidth = d.isPhone ? 260.0 : (d.isTv ? 260.0 : 280.0);
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final cover = twitchImage(
      run.boxArtUrl ?? twitchBoxArtTemplate(run.gameId),
      285,
      380,
    );
    final title = playthroughTitle(l, run);
    // How much of the playthrough has been watched.
    final watched =
        run.parts
            .where((x) => progress[x.file.progressKey]?.watched ?? false)
            .length /
        run.parts.length;
    return StreamPage(
      key: const ValueKey('twitch-playthrough-page'),
      title: title,
      poster: cover,
      header: CoverHead(
        cover: cover,
        seed: 'category-${run.gameId}',
        kind: run.channel,
        name: title,
        facts: [
          l.twitchArchiveParts(run.parts.length),
          if (range.isNotEmpty) range,
          if (run.gameTime > Duration.zero)
            l.twitchArchiveGameTime(run.gameTime.inHours),
        ].join(' · '),
        action: KButton(
          key: const ValueKey('twitch-playthrough-continue'),
          primary: true,
          lens: true,
          autofocus: true,
          progress: started ? watched : null,
          onPressed: () => _play(next),
          icon: Icons.play_arrow_rounded,
          label: started
              ? l.twitchArchiveContinuePart(next + 1)
              : l.twitchArchiveStartPart(next + 1),
        ),
      ),
      children: [
        EpisodeRow(
          key: const ValueKey('twitch-playthrough-parts'),
          count: run.parts.length,
          cardWidth: cardWidth,
          cardHeight: cardWidth * 9 / 16 + 76 * textScale,
          startIndex: _progress == null ? null : next,
          rangeLabel: (first, last) => (
            l.showEpisodeRange(first + 1, last + 1),
            l.showEpisodeRangeLabel(first + 1, last + 1),
          ),
          itemBuilder: (context, i, node) => _PartCard(
            key: ValueKey('twitch-part-${run.parts[i].file.assetId}'),
            focusNode: node,
            part: run.parts[i],
            count: run.parts.length,
            width: cardWidth,
            next: i == next && started,
            progress: progress[run.parts[i].file.progressKey],
            onTap: () => _play(i),
            onMenu: (at) => showSavedFileMenu(
              context,
              run.parts[i].file,
              position: at,
              progress: progress[run.parts[i].file.progressKey],
              onPlay: () => _play(i),
            ),
          ),
        ),
      ],
    );
  }
}

/// A part: its number big, date, title, length and progress.
class _PartCard extends StatelessWidget {
  const _PartCard({
    super.key,
    required this.part,
    required this.count,
    required this.width,
    required this.next,
    required this.progress,
    required this.onTap,
    this.onMenu,
    this.focusNode,
  });

  final TwitchArchivePart part;
  final int count;
  final double width;
  final bool next;
  final Progress? progress;
  final VoidCallback onTap;

  /// UI-063: the menu of the part, at the gesture (global).
  final ValueChanged<Offset>? onMenu;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final f = part.file;
    final p = progress;
    final label = l.twitchArchivePartOf(part.number, count);
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KFocusable(
            focusNode: focusNode,
            onActivate: onTap,
            onContextMenu: onMenu,
            lift: true,
            semanticLabel: '$label, ${f.title}',
            builder: (context, focused) => AspectRatio(
              aspectRatio: 16 / 9,
              child: ColoredBox(
                color: KColors.bgElevated2,
                child: Stack(
                  children: [
                    // TWI-028: the cover saved with the stream, offline.
                    if (f.thumbnailPath case final cover?)
                      Positioned.fill(
                        key: ValueKey('twitch-part-cover-${f.assetId}'),
                        child: Artwork(
                          url: cover,
                          seed: 'stream-${f.assetId}',
                          style: ArtStyle.backdrop,
                        ),
                      )
                    else
                      Center(
                        child: Text(
                          '${part.number}',
                          style: theme.textTheme.displayMedium?.copyWith(
                            color: KColors.onArt.withValues(
                              alpha: next ? .95 : .6,
                            ),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (p?.watched ?? false)
                      const Positioned(
                        right: 8,
                        top: 8,
                        child: Icon(
                          Icons.check_circle_rounded,
                          color: KColors.onArt,
                          size: 20,
                        ),
                      ),
                    if (f.duration case final du?)
                      Positioned(
                        right: 8,
                        bottom: p == null || p.watched ? 8 : 14,
                        child: ArtMark(child: Text(archiveDuration(du))),
                      ),
                    if (p != null && !p.watched)
                      Positioned(
                        left: 8,
                        right: 8,
                        bottom: 6,
                        child: _ProgressBar(progress: p),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            // As on the picture: a long press opens the menu.
            onLongPressStart: onMenu == null
                ? null
                : (e) => onMenu!(e.globalPosition),
            onSecondaryTapUp: onMenu == null
                ? null
                : (e) => onMenu!(e.globalPosition),
            excludeFromSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    label,
                    _day(context, f.recordedAt),
                  ].where((s) => s.isNotEmpty).join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium,
                ),
                Text(
                  f.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------ playback

/// Where a saved file starts: where it was left, else at [gameStart].
int _startMs(Progress? p, Duration gameStart) =>
    p != null && !p.watched && p.positionMs > 0
    ? p.positionMs
    : gameStart.inMilliseconds;

PlayRequest _request(
  TwitchSavedFile f,
  String title,
  Progress? p, {
  Duration gameStart = Duration.zero,
}) =>
    savedFileRequest(f, title: title, startPositionMs: _startMs(p, gameStart));

typedef _OnProgress = void Function(int positionMs, int durationMs);

/// Saves the positions of [f] under its progress key.
_OnProgress _saver(AppServices services, TwitchSavedFile f) {
  final key = f.progressKey;
  if (key == null) return (_, _) {};
  final writer = ProgressWriter(services.keepsPlace);
  return (pos, dur) {
    if (pos <= 0 || dur <= 0) return;
    writer.add(
      Progress(
        itemId: key,
        positionMs: pos,
        durationMs: dur,
        updatedAt: services.clock(),
      ),
    );
  };
}

/// Where [key] goes on (TWI-015): the newest position of the file or of
/// its linked VOD or recording (watched online on another device), else
/// [known].
Future<Progress?> _resume(
  AppServices services,
  String? key,
  Progress? known,
) async =>
    await twitchLinkedResume(services.library, key) ??
    known ??
    (key == null ? null : await services.library.progress(key));

/// Plays part [index] of [run] from where it was left; «Далее» at the end
/// is the next part, from its game's start.
Future<void> playArchivePart(
  BuildContext context,
  TwitchPlaythrough run,
  int index, {
  Progress? progress,
}) async {
  final services = Services.read(context);
  final l = context.l10n;
  String title(int i) =>
      '${playthroughTitle(l, run)} · ${l.twitchArchivePart(run.parts[i].number)}';

  Future<TwitchSavedNext?> Function() nextOf(int i) => () async {
    final n = i + 1;
    if (n >= run.parts.length) return null;
    final part = run.parts[n];
    final key = part.file.progressKey;
    final p = key == null ? null : await _resume(services, key, null);
    return TwitchSavedNext(
      file: part.file,
      request: _request(part.file, title(n), p, gameStart: part.gameStart),
      onProgress: _saver(services, part.file),
      loadNext: nextOf(n),
    );
  };

  final part = run.parts[index];
  final p = await _resume(services, part.file.progressKey, progress);
  if (!context.mounted) return;
  await _openPlayer(
    context,
    services,
    part.file,
    _request(part.file, title(index), p, gameStart: part.gameStart),
    onProgress: _saver(services, part.file),
    loadNext: nextOf(index),
  );
}

/// Plays a saved stream without a game from where it was left, or at
/// [startAt].
Future<void> playArchiveFile(
  BuildContext context,
  TwitchSavedFile file, {
  Progress? progress,
  Duration? startAt,
  Future<bool> Function()? clear,
}) async {
  final services = Services.read(context);
  final p = startAt != null
      ? null
      : await _resume(services, file.progressKey, progress);
  if (clear != null && !await clear() || !context.mounted) return;
  return _openPlayer(
    context,
    services,
    file,
    _request(file, file.title, p, gameStart: startAt ?? Duration.zero),
    onProgress: _saver(services, file),
  );
}

Future<void> _openPlayer(
  BuildContext context,
  AppServices services,
  TwitchSavedFile file,
  PlayRequest request, {
  required _OnProgress onProgress,
  Future<TwitchSavedNext?> Function()? loadNext,
}) async {
  VideoOpening.drop(forVideo: true);
  services.music.pause();
  await Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      // TWI-028: video, chat, chapters and cover together, offline.
      builder: (_) => TwitchSavedPlayerScreen(
        file: file,
        request: request,
        onProgress: onProgress,
        loadNext: loadNext,
      ),
    ),
  );
}
