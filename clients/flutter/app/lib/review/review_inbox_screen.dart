// SPDX-License-Identifier: MPL-2.0
//
// The review inbox «На проверку» (META-016): recognitions the app is not
// sure about (a result shown with a «проверьте» mark) and files no result
// fitted. Each entry shows its candidates with posters and a short
// «почему» line from the match explanation; the user answers «Верно»,
// picks another candidate, searches by title and year, or says it is not
// a movie.
//
// DSN-054: one question on the page, «Это оно?», with the poster as its
// lamp. The other candidates stand beside each other as posters; touching
// one makes it the question and changes the light. Search, a pasted link,
// the numbering and the files are behind «Не нашлось?» and closed rows. The
// list can be gone through one by one ([ReviewRunScreen]), every answer can
// be taken back from the header ([ReviewPending]).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;
import 'package:pa_haptics/pa_haptics.dart';

import '../errors/friendly_errors.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/followed_item.dart';
import '../services/app_services.dart';
import '../start/first_frame.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/art_room.dart';
import '../widgets/back_icon.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_tiles.dart';
import 'field_sources.dart';
import 'folder_rules_section.dart';
import 'knowledge_section.dart';
import '../widgets/calm_error.dart';
import '../widgets/k_panel.dart';
import '../widgets/form_window.dart';
import '../widgets/format.dart';
import '../widgets/thing_row.dart';
import '../widgets/undo_snack.dart' show kUndoSnackDuration;
import '../widgets/work_page.dart';

/// Sites an id can come from (UI-012); brand names, not translated.
const reviewSourceNames = {
  'tmdb': 'TMDB', // l10n-ignore
  'tvdb': 'TheTVDB', // l10n-ignore
  'imdb': 'IMDb', // l10n-ignore
  'anidb': 'AniDB', // l10n-ignore
  'anilist': 'AniList', // l10n-ignore
  'mal': 'MyAnimeList', // l10n-ignore
  'shikimori': 'Shikimori', // l10n-ignore
};

String _sourceName(String source) => reviewSourceNames[source] ?? source;

/// One signal of «Почему?» (UI-012): its text and whether it speaks for
/// the candidate (true), against it (false) or neither (null).
typedef ReviewSignal = ({String text, bool? good});

/// A score adjustment as signed whole percent: `−8`, `+2` (META-036).
String _delta(double v) {
  final n = (v * 100).round();
  return n < 0 ? '\u2212${-n}' : '+$n';
}

/// The title and its adjustments (META-036): the similarity of the titles
/// alone, then what the years, the remake rule and the type changed. A
/// match stored before the split has only the score, shown as before.
List<ReviewSignal> _titleSignals(AppLocalizations l, MatchSignals s) {
  final out = <ReviewSignal>[];
  final sim = s.titleSimilarity;
  final title = sim ?? s.title;
  if (title > 0) {
    out.add((
      text: l.reviewWhyTitle((title * 100).round()),
      good: title >= 0.85,
    ));
  }
  final marker = s.lostMarker;
  if (marker != null) {
    out.add((text: l.reviewWhyLostMarker(marker.toUpperCase()), good: false));
  }
  final (fy, y) = (s.fileYear, s.year);
  if (fy != null && y != null) {
    final gap = (fy - y).abs();
    final adj = s.yearAdjust;
    out.add(switch (adj) {
      _ when gap <= 1 => (text: l.reviewWhyYearSame(y), good: true),
      final a? when sim != null && (a * 100).round() != 0 => (
        text: l.reviewWhyYearOff(gap, _delta(a)),
        good: false,
      ),
      _ => (text: l.reviewWhyYearDiffers(fy, y), good: false),
    });
  }
  if (sim != null) {
    final remake = s.remakeAdjust;
    if (remake != null && (remake * 100).round() != 0) {
      out.add((text: l.reviewWhyRemake(_delta(remake)), good: false));
    }
    final kind = s.kindAdjust;
    if (kind != null && (kind * 100).round() < 0) {
      out.add((text: l.reviewWhyKindOff(_delta(kind)), good: false));
    }
  }
  return out;
}

/// What the layout self-check found (BUG-075, META-038): the files do not
/// fit the seasons of the title.
List<String> _layoutReasons(AppLocalizations l, MatchSignals s) {
  final (scan, name) = (s.scanSeason, s.nameSeason);
  return [
    if (scan != null && name != null) l.reviewWhySeasonConflict(scan, name),
    if (s.seasonCollision case final seasons?)
      l.reviewWhySeasonCollision(seasons.split(',').join(', ')),
    if (s.beyondProvider case final episode?)
      l.reviewWhyBeyondProvider(episode),
    if (s.unplaced) l.reviewWhyUnplaced,
    if (s.specialGuessed) l.reviewWhySpecialGuessed,
  ];
}

/// The signals behind a candidate's score, strongest first: what
/// «Почему?» lists.
List<ReviewSignal> reviewSignals(AppLocalizations l, MatchSignals s) {
  // BUG-075: the scan and the renumbering read another season for a file
  // of the work: the strongest reason to check, so it comes first.
  final out = <ReviewSignal>[
    for (final text in _layoutReasons(l, s)) (text: text, good: false),
  ];
  if (s.tier == 'id') {
    return [
      ...out,
      (text: l.reviewWhyById(_sourceName(s.provider)), good: true),
    ];
  }
  if (s.provider == 'trace_moe') {
    return [
      ...out,
      (text: l.reviewWhyFrames((s.title * 100).round()), good: true),
    ];
  }
  // META-012: the file's hash named the work at OpenSubtitles.
  if (s.provider == 'opensubtitles') {
    return [...out, (text: l.reviewWhyFileHash, good: true)];
  }
  out.addAll(_titleSignals(l, s));
  if (s.episodesBad > 0) {
    out.add((text: l.reviewWhyEpisodesMissing(s.episodesBad), good: false));
  } else if (s.episodesOk > 0) {
    out.add((text: l.reviewWhyEpisodesFit, good: true));
  }
  final d = s.durationError;
  if (d != null && d <= 0.10) {
    out.add((text: l.reviewWhyDurationFits, good: true));
  }
  if (d != null && d > 0.20) {
    out.add((text: l.reviewWhyDurationDiffers, good: false));
  }
  if (s.language == true) out.add((text: l.reviewWhyLanguage, good: true));
  if (s.tied) out.add((text: l.reviewWhyTied, good: false));
  if (s.provider == 'anime_offline_database') {
    out.add((text: l.reviewWhyAnimeDb, good: null));
  }
  if (s.provider == 'translation') {
    out.add((text: l.reviewWhyTranslated, good: null));
  }
  return out;
}

/// The type a work becomes when it takes [c] (UI-012), or null when it
/// keeps its own.
String? reviewKindAfter(String workKind, MatchCandidate c) {
  final want = switch ((c.provider, c.extKind)) {
    ('anilist', _) => 'anime',
    (_, 'movie') => 'movie',
    _ when workKind == 'movie' => 'show',
    _ => workKind,
  };
  return want == workKind ? null : want;
}

String _kindLabel(AppLocalizations l, String kind) => switch (kind) {
  'movie' => l.reviewKindMovie,
  'anime' => l.reviewKindAnime,
  _ => l.reviewKindShow,
};

/// What a fix covers, for its snack bar (UI-012).
String reviewReportText(AppLocalizations l, FixReport r) {
  final files = r.files > 0 ? l.reviewDoneFiles(r.files) : null;
  final rule = switch (r.folders.firstOrNull) {
    null => null,
    '' => l.reviewDoneRuleRoot,
    final f => l.reviewDoneRule(f),
  };
  return [?files, ?rule].join('. ');
}

/// The «почему» line of a candidate: its strongest signals.
String reviewWhy(AppLocalizations l, MatchSignals s) {
  // BUG-075: a season the scan and the renumbering read differently is
  // what the user is asked about, whatever found the work.
  final parts = _layoutReasons(l, s);
  String why(String part) => l.reviewWhy([...parts, part].join(' · '));
  if (s.tier == 'id') return why(l.reviewWhyById(_sourceName(s.provider)));
  // META-031: an entry the frames named — the share of frames says it all.
  if (s.provider == 'trace_moe') {
    return why(l.reviewWhyFrames((s.title * 100).round()));
  }
  // META-012: the file's hash named the work at OpenSubtitles.
  if (s.provider == 'opensubtitles') return why(l.reviewWhyFileHash);
  if (s.provider == 'anime_offline_database') parts.add(l.reviewWhyAnimeDb);
  // META-041: a guess by the meaning of the title.
  if (s.provider == 'translation') parts.add(l.reviewWhyTranslated);
  parts.addAll(_titleSignals(l, s).map((x) => x.text));
  if (s.episodesBad > 0) {
    parts.add(l.reviewWhyEpisodesMissing(s.episodesBad));
  } else if (s.episodesOk > 0) {
    parts.add(l.reviewWhyEpisodesFit);
  }
  final d = s.durationError;
  if (d != null && d <= 0.10) parts.add(l.reviewWhyDurationFits);
  if (d != null && d > 0.20) parts.add(l.reviewWhyDurationDiffers);
  if (s.language == true) parts.add(l.reviewWhyLanguage);
  if (s.tied) parts.add(l.reviewWhyTied);
  return parts.isEmpty ? '' : l.reviewWhy(parts.join(' · '));
}

/// The «На проверку» row of Settings → Медиатека, with the count as a
/// badge; nothing where the library has no inbox.
class ReviewInboxTile extends StatefulWidget {
  const ReviewInboxTile({super.key});

  @override
  State<ReviewInboxTile> createState() => _ReviewInboxTileState();
}

class _ReviewInboxTileState extends State<ReviewInboxTile> {
  ReviewInbox? _inbox;
  StreamSubscription<void>? _sub;
  ReviewCount? _count;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inbox = Services.of(context).reviewInbox;
    if (!identical(inbox, _inbox)) {
      _sub?.cancel();
      _inbox = inbox;
      _sub = inbox?.changes.listen((_) => _load());
      _load();
    }
  }

  Future<void> _load() async {
    final inbox = _inbox;
    if (inbox == null) return;
    try {
      final c = await inbox.count();
      if (mounted) setState(() => _count = c);
    } catch (_) {
      // The row stays without a count.
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inbox = _inbox;
    if (inbox == null) return const SizedBox.shrink();
    final l = context.l10n;
    final c = _count;
    return SettingsTile(
      key: const ValueKey('settings-review-inbox'),
      icon: Icons.fact_check_outlined,
      title: l.reviewInboxTitle,
      subtitle: c == null
          ? null
          : c.total == 0
          ? l.reviewInboxSubtitleEmpty
          : l.reviewInboxSubtitle(c.check, c.manual),
      subtitleLines: 2,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (c != null && c.total > 0) _Badge(count: c.total),
          Icon(Icons.chevron_right, color: KColors.textTertiary),
        ],
      ),
      onTap: () async {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ReviewInboxScreen(inbox: inbox),
          ),
        );
        _load();
      },
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('review-inbox-badge'),
    margin: const EdgeInsets.only(right: 6),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.primary,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      '$count',
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: Theme.of(context).colorScheme.onPrimary,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

/// The list of the inbox.
class ReviewInboxScreen extends StatefulWidget {
  const ReviewInboxScreen({super.key, required this.inbox});
  final ReviewInbox inbox;

  @override
  State<ReviewInboxScreen> createState() => _ReviewInboxScreenState();
}

class _ReviewInboxScreenState extends State<ReviewInboxScreen> {
  List<ReviewEntry>? _entries;

  /// An answer may be told after its page has closed.
  late final StreamSubscription<void> _sub;

  /// The last answer of «One by one»; left with the list, it is told.
  final _pending = ReviewPending();

  @override
  void initState() {
    super.initState();
    _sub = widget.inbox.changes.listen((_) => _load());
    _pending
      ..addListener(_changed)
      ..onFailed = _notKept
      ..onTold = _load;
    _load();
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    _pending
      ..removeListener(_changed)
      ..dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  ScaffoldMessengerState? _messenger;

  void _changed() {
    if (mounted) setState(() {});
  }

  void _notKept(Object e) {
    final m = _messenger;
    if (m == null || !m.mounted) return;
    final l = lookupAppLocalizations(Localizations.localeOf(m.context));
    m.showSnackBar(
      SnackBar(content: Text(l.reviewFolderFailed(errorTextOf(l, e)))),
    );
  }

  Future<void> _load() async {
    final e = await widget.inbox.entries();
    if (mounted) setState(() => _entries = e);
  }

  Future<void> _openEntry(ReviewEntry entry) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReviewEntryScreen(inbox: widget.inbox, entry: entry),
      ),
    );
    await _load();
  }

  /// One after the other, from the first.
  Future<void> _run(List<ReviewEntry> entries) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReviewRunScreen(
          inbox: widget.inbox,
          entries: entries,
          pending: _pending,
        ),
      ),
    );
    await _load();
    // The button that opened the run may be gone with the entries: the
    // remote starts at the head of the list, where «Отменить» is.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !KDensity.of(context).isTv) return;
      final scope = FocusScope.of(context);
      if (scope.focusedChild == null) scope.nextFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final entries = _entries?.where((e) => !_pending.holds(e.workId)).toList();
    final many = (entries?.length ?? 0) > 1;
    final said = _pending.said;
    return WorkPage(
      title: l.reviewInboxTitle,
      measure: 860,
      under: said == null
          ? null
          : Semantics(
              liveRegion: true,
              child: Text(
                said,
                key: const ValueKey('review-said'),
                style: rowDetailStyle(context),
              ),
            ),
      actions: [
        if (said != null) _UndoButton(pending: _pending, onUndo: _pending.undo),
        if (many)
          KButton(
            key: const ValueKey('review-run'),
            icon: Icons.play_arrow_rounded,
            primary: !d.isTv,
            label: l.reviewRunStart,
            onPressed: () => _run(entries!),
          ),
      ],
      slivers: [
        if (entries == null)
          const SliverToBoxAdapter(child: WorkWaiting())
        else if (entries.isEmpty)
          SliverToBoxAdapter(
            child: WorkEmpty(
              icon: Icons.check_rounded,
              title: l.reviewInboxSubtitleEmpty,
              message: l.reviewInboxEmpty,
              messageKey: const ValueKey('review-inbox-empty'),
              action: said == null ? workWayOut(context) : null,
            ),
          )
        else
          SliverList.builder(
            itemCount: entries.length,
            itemBuilder: (context, i) => _EntryRow(
              entry: entries[i],
              // Not while a question is on top: a row that becomes the first
              // one would take the remote from it.
              autofocus:
                  d.isTv && i == 0 && (ModalRoute.isCurrentOf(context) ?? true),
              onTap: () => _openEntry(entries[i]),
            ),
          ),
      ],
    );
  }
}

/// How sure the app is, in words; the percent is under «Why?».
String reviewSureWord(AppLocalizations l, double score) => score >= .9
    ? l.reviewSureAlmost
    : score >= .72
    ? l.reviewSureLikely
    : score >= .45
    ? l.reviewSureMaybe
    : l.reviewSureHardly;

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.entry,
    required this.onTap,
    this.autofocus = false,
  });
  final ReviewEntry entry;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final shown = entry.current;
    final check = entry.state == ReviewState.check;
    return ThingRow(
      key: ValueKey('review-entry-${entry.workId}'),
      autofocus: autofocus,
      semanticLabel: entry.title,
      picture: _Poster(
        url: entry.posterUrl ?? shown?.posterUrl,
        seed: entry.title,
        height: d.isTv ? 84 : 76,
      ),
      title: entry.title,
      detail: [
        check ? l.reviewStateCheck : l.reviewStateManual,
        if (entry.confidence case final c? when check) reviewSureWord(l, c),
        l.reviewFiles(entry.files),
      ].join(' · '),
      below: entry.samplePath.isEmpty && entry.localTitle == entry.title
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Builder(
                builder: (context) => Text(
                  entry.samplePath.isEmpty
                      ? entry.localTitle
                      : displayFilePath(context.l10n, entry.samplePath),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: rowDetailStyle(context)?.copyWith(
                    color: RowInk.of(context) ?? KColors.textTertiary,
                  ),
                ),
              ),
            ),
      trailing: const RowChevron(),
      onTap: onTap,
    );
  }
}

/// The poster of a title; without one a quiet place of the same shape.
class _Poster extends StatelessWidget {
  const _Poster({
    super.key,
    required this.url,
    required this.seed,
    required this.height,
  });
  final String? url;
  final String seed;
  final double height;

  @override
  Widget build(BuildContext context) {
    final u = url;
    final radius = BorderRadius.circular(KDensity.of(context).cardRadius * .5);
    if (u != null && u.isNotEmpty) {
      return ThingPicture(url: u, seed: seed, aspect: 2 / 3, size: height);
    }
    return Container(
      width: height * 2 / 3,
      height: height,
      decoration: BoxDecoration(
        color: KColors.overlay(.08),
        borderRadius: radius,
      ),
      child: Icon(
        Icons.movie_outlined,
        size: height * .3,
        color: RowInk.of(context) ?? KColors.textTertiary,
      ),
    );
  }
}

/// An answer to «Это оно?»: what to tell the library, and what is said of it.
typedef ReviewAnswer = ({
  Future<FixReport?> Function() apply,

  // Once it is told; while it still can be taken back.
  String done,
  String said,
});

/// The last answer, given and not told to the library yet (DSN-054): for a
/// few seconds «Отменить» in the header of the list or of the next question
/// takes it back. It is told when its time is over, when the next one is
/// given, or when the list is left.
class ReviewPending extends ChangeNotifier {
  Timer? _timer;
  int? _work, _telling;
  ReviewAnswer? _answer;
  bool _gone = false;

  /// The remote or the keyboard stands on «Отменить»: time does not run out
  /// under it.
  bool held = false;

  /// What is said of it while it can be taken back.
  String? get said => _answer?.said;

  /// Whether [workId] is answered already: the list leaves it out.
  bool holds(int workId) => workId == _work || workId == _telling;

  /// What went wrong when an answer was told; its question stays in the list.
  void Function(Object error)? onFailed;

  /// Told: the list reads itself anew before the entry is let go.
  Future<void> Function()? onTold;

  Future<void> give(int workId, ReviewAnswer answer) async {
    await tell();
    if (_gone) {
      await answer.apply();
      return;
    }
    // UI-062: something is done, «Отменить» is there.
    Haptics.play(HapticEvent.warning);
    _answer = answer;
    _work = workId;
    _wait(kUndoSnackDuration);
    notifyListeners();
  }

  void _wait(Duration time) {
    _timer?.cancel();
    _timer = Timer(time, () {
      if (held) {
        _wait(const Duration(seconds: 2));
      } else {
        unawaited(tell());
      }
    });
  }

  /// Taken back; the work it was about.
  int? undo() {
    final work = _work;
    _timer?.cancel();
    _answer = null;
    _work = null;
    notifyListeners();
    return work;
  }

  Future<void> tell() async {
    final a = _answer;
    if (a == null) return;
    _timer?.cancel();
    _telling = _work;
    _answer = null;
    _work = null;
    if (!_gone) notifyListeners();
    try {
      await a.apply();
    } catch (e) {
      debugPrint('Review answer not kept: $e');
      onFailed?.call(e);
    }
    if (!_gone) await onTold?.call();
    _telling = null;
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    // Nothing is lost with the page.
    _gone = true;
    unawaited(tell());
    super.dispose();
  }
}

/// The whole list, one question after the other (DSN-054). What was answered
/// last stays in [pending] for a while, on the list too.
class ReviewRunScreen extends StatefulWidget {
  const ReviewRunScreen({
    super.key,
    required this.inbox,
    required this.entries,
    required this.pending,
  });

  final ReviewInbox inbox;
  final List<ReviewEntry> entries;
  final ReviewPending pending;

  @override
  State<ReviewRunScreen> createState() => _ReviewRunScreenState();
}

class _ReviewRunScreenState extends State<ReviewRunScreen> {
  int _at = 0;

  void _next() {
    // Past the last one: the list shows what was answered.
    if (_at + 1 >= widget.entries.length) {
      Navigator.of(context).pop();
    } else {
      _show(_at + 1);
    }
  }

  /// Another question. The remote leaves the one before, so it starts at the
  /// «Yes» of the new one and not nowhere.
  void _show(int at) {
    FocusScope.of(context).focusedChild?.unfocus();
    setState(() => _at = at);
  }

  Future<void> _answer(ReviewAnswer a) async {
    await widget.pending.give(widget.entries[_at].workId, a);
    if (mounted) _next();
  }

  void _undo() {
    final work = widget.pending.undo();
    final at = widget.entries.indexWhere((e) => e.workId == work);
    if (at >= 0) _show(at);
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entries[_at];
    final motion = PaMotion.of(context);
    return AnimatedSwitcher(
      duration: motion.page.duration,
      switchInCurve: motion.emphasized,
      child: ReviewQuestion(
        key: ValueKey('review-question-${entry.workId}'),
        inbox: widget.inbox,
        entry: entry,
        step: context.l10n.reviewRunOf(_at + 1, widget.entries.length),
        pending: widget.pending,
        onUndo: _undo,
        onSkip: _next,
        onAnswer: _answer,
        onKindChanged: _next,
      ),
    );
  }
}

/// What the last answer was and its «Отменить», in a header: in reach of the
/// finger, the mouse and the remote alike (one press up from «Да»).
class _UndoButton extends StatefulWidget {
  const _UndoButton({required this.pending, required this.onUndo});

  final ReviewPending pending;
  final VoidCallback onUndo;

  @override
  State<_UndoButton> createState() => _UndoButtonState();
}

class _UndoButtonState extends State<_UndoButton> {
  late final FocusNode _node = FocusNode(debugLabel: 'review-undo')
    ..addListener(() => widget.pending.held = _node.hasFocus);

  @override
  void dispose() {
    if (_node.hasFocus) widget.pending.held = false;
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    // Large text on a phone leaves no room for the word.
    if (KDensity.of(context).isCompact(context) &&
        MediaQuery.textScalerOf(context).scale(10) > 13) {
      return RowButton(
        key: const ValueKey('review-undo'),
        focusNode: _node,
        icon: Icons.undo_rounded,
        label: l.commonUndo,
        filled: true,
        onPressed: widget.onUndo,
      );
    }
    return KButton(
      key: const ValueKey('review-undo'),
      focusNode: _node,
      icon: Icons.undo_rounded,
      label: l.commonUndo,
      onPressed: widget.onUndo,
    );
  }
}

/// One work and its question. Also the «Исправить распознавание» page of an
/// item ([showReviewForItem]).
class ReviewEntryScreen extends StatefulWidget {
  const ReviewEntryScreen({
    super.key,
    required this.inbox,
    required this.entry,
  });
  final ReviewInbox inbox;
  final ReviewEntry entry;

  @override
  State<ReviewEntryScreen> createState() => _ReviewEntryScreenState();
}

class _ReviewEntryScreenState extends State<ReviewEntryScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _answer(ReviewAnswer a) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    try {
      final report = await a.apply();
      messenger?.showSnackBar(
        SnackBar(
          key: const ValueKey('review-done'),
          content: Text(reviewDoneText(l, a.done, report)),
        ),
      );
      nav.pop(report);
    } catch (e) {
      if (mounted) {
        setState(() => _error = l.reviewFolderFailed(errorTextOf(l, e)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ReviewQuestion(
    inbox: widget.inbox,
    entry: widget.entry,
    busy: _busy,
    error: _error,
    onAnswer: _answer,
    onKindChanged: () {
      if (mounted) Navigator.of(context).pop();
    },
  );
}

/// Short: how many files were corrected; a confirmed one just says so.
String reviewDoneText(AppLocalizations l, String done, FixReport? r) =>
    r != null && r.files > 0 ? l.reviewDoneFiles(r.files) : done;

/// «Это оно?»
class ReviewQuestion extends StatefulWidget {
  const ReviewQuestion({
    super.key,
    required this.inbox,
    required this.entry,
    required this.onAnswer,
    this.busy = false,
    this.error,
    this.step,
    this.pending,
    this.onUndo,
    this.onSkip,
    this.onKindChanged,
  });

  final ReviewInbox inbox;
  final ReviewEntry entry;
  final ValueChanged<ReviewAnswer> onAnswer;
  final bool busy;

  /// The answer was not kept.
  final String? error;

  /// «2 of 9».
  final String? step;

  /// The answer before, while it can be taken back with [onUndo].
  final ReviewPending? pending;
  final VoidCallback? onUndo;

  /// To the next one without an answer.
  final VoidCallback? onSkip;

  /// The type of the work changed: it is looked up anew.
  final VoidCallback? onKindChanged;

  @override
  State<ReviewQuestion> createState() => _ReviewQuestionState();
}

class _ReviewQuestionState extends State<ReviewQuestion> {
  late final _title = TextEditingController(text: _e.localTitle);
  late final _year = TextEditingController(text: _e.year?.toString() ?? '');
  final _paste = TextEditingController();
  final _scroll = ScrollController();
  final _yes = FocusNode(debugLabel: 'review-yes');

  /// The one the question is about.
  late MatchCandidate? _picked = _e.current ?? _e.candidates.firstOrNull;
  List<MatchCandidate>? _found;
  IdLookup? _pasted;
  String? _searchError;
  String? _pasteError;
  bool _looking = false;

  /// On a TV every question starts at its «Yes», or at «Not found?» when
  /// there is nothing to say yes to, wherever the remote or a pointer was.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && KDensity.of(context).isTv) _yes.requestFocus();
    });
  }

  ReviewEntry get _e => widget.entry;
  bool get _busy => widget.busy || _looking;

  @override
  void dispose() {
    _title.dispose();
    _year.dispose();
    _paste.dispose();
    _scroll.dispose();
    _yes.dispose();
    super.dispose();
  }

  /// UI-012: what a pasted id or link names.
  Future<void> _lookup() async {
    final text = _paste.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() {
      _looking = true;
      _pasteError = null;
    });
    try {
      final r = await widget.inbox.lookup(_e.workId, text);
      if (!mounted) return;
      setState(() => _pasted = r);
      // One title behind the link: that is the question now.
      if (r.candidates.length == 1) _pick(r.candidates.single);
    } catch (e) {
      if (mounted) {
        setState(() {
          _pasted = null;
          _pasteError = context.l10n.reviewPasteFailed(
            errorTextOf(context.l10n, e),
          );
        });
      }
    } finally {
      if (mounted) setState(() => _looking = false);
    }
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty || !mounted) return;
    _paste.text = text;
    await _lookup();
  }

  Future<void> _search() async {
    final title = _title.text.trim();
    if (title.isEmpty || _busy) return;
    setState(() {
      _looking = true;
      _searchError = null;
    });
    try {
      final r = await widget.inbox.search(
        _e.workId,
        title,
        year: int.tryParse(_year.text.trim()),
      );
      if (mounted) setState(() => _found = r);
    } catch (e) {
      if (mounted) {
        setState(
          () => _searchError = context.l10n.reviewSearchFailed(
            errorTextOf(context.l10n, e),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _looking = false);
    }
  }

  /// Another one becomes the question: back to it, the remote on «Yes».
  void _pick(MatchCandidate c) {
    setState(() => _picked = c);
    if (_scroll.hasClients && _scroll.offset > 0) {
      final motion = PaMotion.of(context);
      if (motion.reduceMotion) {
        _scroll.jumpTo(0);
      } else {
        unawaited(
          _scroll.animateTo(
            0,
            duration: motion.normal,
            curve: motion.emphasized,
          ),
        );
      }
    }
    _yes.requestFocus();
  }

  void _sayYes() {
    final c = _picked;
    if (c == null) return;
    final l = context.l10n;
    widget.onAnswer(
      c.current
          ? (
              apply: () => widget.inbox.confirm(_e.workId),
              done: l.reviewDoneConfirmed,
              said: l.reviewRunKept(c.title),
            )
          : (
              apply: () => widget.inbox.choose(_e.workId, c),
              done: l.reviewDoneChosen(c.title),
              said: l.reviewRunChosen(c.title),
            ),
    );
  }

  void _notMedia() => widget.onAnswer((
    apply: () async {
      await widget.inbox.notMedia(_e.workId);
      return null;
    },
    done: context.l10n.reviewDoneNotMedia,
    said: context.l10n.reviewRunNotMedia,
  ));

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final picked = _picked;
    final others = [
      for (final c in _e.candidates)
        if (picked == null || !c.sameAs(picked)) c,
    ];
    final compact = d.isCompact(context);
    return Scaffold(
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, box) {
            final side = math.max(
              d.pageInsets.left,
              (box.maxWidth - kWorkMeasure) / 2,
            );
            return SingleChildScrollView(
              controller: _scroll,
              padding: EdgeInsets.fromLTRB(
                side,
                d.isTv ? d.safeTop(context) : d.pageInsets.top,
                side,
                d.bottomOf(context) + 40,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(context),
                  if (picked == null)
                    _nothing(context)
                  else
                    _question(context, picked, compact: compact, box: box),
                  if (widget.error case final e?)
                    Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: CalmErrorText(
                        e,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  if (others.isNotEmpty) ...[
                    _heading(context, l.reviewCandidates),
                    _PosterRow(
                      candidates: others,
                      keyOf: (c) => ValueKey('review-choose-${c.extId}'),
                      onPick: _pick,
                    ),
                  ],
                  SizedBox(height: d.isTv ? 18 : 26),
                  // META-043: which source gave which field of the card.
                  FieldSourcesSection(itemId: _e.itemId),
                  _notFound(context, open: picked == null),
                  FolderRulesSection(
                    inbox: widget.inbox,
                    itemId: _e.itemId,
                    onKindChanged: widget.onKindChanged,
                  ),
                  KnowledgeSection(inbox: widget.inbox, itemId: _e.itemId),
                  FormOutset(
                    child: ThingRow(
                      key: const ValueKey('review-not-media'),
                      title: l.reviewNotMedia,
                      titleStyle: Theme.of(context).textTheme.titleSmall,
                      detail: l.reviewNotMediaHint,
                      enabled: !_busy,
                      trailing: Builder(
                        builder: (context) => Icon(
                          Icons.block_rounded,
                          color: RowInk.of(context) ?? KColors.textSecondary,
                        ),
                      ),
                      onTap: _notMedia,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _heading(BuildContext context, String text) => Padding(
    padding: EdgeInsets.fromLTRB(0, KDensity.of(context).isTv ? 20 : 30, 0, 12),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    ),
  );

  /// The way back, where one is in the list, the way past.
  Widget _header(BuildContext context) {
    final pending = widget.pending;
    if (pending == null) return _headerWith(context, null);
    return ListenableBuilder(
      listenable: pending,
      builder: (context, _) => _headerWith(context, pending.said),
    );
  }

  /// [said]: of the answer before, which can be taken back.
  Widget _headerWith(BuildContext context, String? said) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final skip = widget.onSkip;
    final compact = d.isCompact(context);
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    if (d.isTv && widget.step == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: d.isTv ? 8 : 14),
      child: Row(
        children: [
          if (!d.isTv)
            Transform.translate(
              offset: const Offset(-10, 0),
              child: RowButton(
                key: const ValueKey('review-back'),
                icon: paBackIcon,
                label: l.commonBack,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          Expanded(
            child: widget.step == null
                ? const SizedBox.shrink()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.step!,
                        key: const ValueKey('review-step'),
                        style: rowDetailStyle(context),
                      ),
                      if (said != null)
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            said,
                            key: const ValueKey('review-said'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: rowDetailStyle(context)
                                ?.copyWith(color: KColors.textPrimary),
                          ),
                        ),
                    ],
                  ),
          ),
          if (said != null) ...[
            const SizedBox(width: 10),
            _UndoButton(pending: widget.pending!, onUndo: widget.onUndo!),
          ],
          if (skip != null) SizedBox(width: d.isTv ? 16 : 10),
          if (skip != null && compact && (said != null || large))
            RowButton(
              key: const ValueKey('review-skip'),
              label: l.reviewRunLater,
              icon: Icons.arrow_forward_rounded,
              filled: true,
              onPressed: _busy ? null : skip,
            )
          else if (skip != null)
            KButton(
              key: const ValueKey('review-skip'),
              label: l.reviewRunLater,
              icon: Icons.arrow_forward_rounded,
              onPressed: _busy ? null : skip,
            ),
        ],
      ),
    );
  }

  /// The file this is about, and how many go with it.
  Widget _file(BuildContext context, {bool centred = false}) {
    final l = context.l10n;
    final align = centred ? TextAlign.center : TextAlign.start;
    return Column(
      crossAxisAlignment: centred
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        if (_e.samplePath.isNotEmpty)
          Text(
            displayFilePath(l, _e.samplePath),
            key: const ValueKey('review-sample-path'),
            textAlign: align,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: rowDetailStyle(context)
                ?.copyWith(color: KColors.textPrimary),
          ),
        const SizedBox(height: 3),
        // UI-012: a choice covers the whole group and teaches its folder.
        Text(
          l.reviewApplyHint(_e.files),
          key: const ValueKey('review-apply-hint'),
          textAlign: align,
          style: rowDetailStyle(context),
        ),
      ],
    );
  }

  Widget _nothing(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(l.reviewNothingTitle, style: theme.headlineLarge),
        ),
        const SizedBox(height: 10),
        _file(context),
        const SizedBox(height: 6),
        Text(
          l.reviewNoCandidates,
          style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
        ),
      ],
    );
  }

  Widget _question(
    BuildContext context,
    MatchCandidate c, {
    required bool compact,
    required BoxConstraints box,
  }) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final motion = PaMotion.of(context);
    final wide = !compact && box.maxWidth >= 640;
    final scored = c.score > 0 && c.signals.tier != 'id';
    final switchTo = reviewKindAfter(_e.kind, c);
    final height = d.isTv
        ? 270.0
        : wide
        ? 384.0
        : math.min(300.0, math.max(150.0, box.maxHeight * .36));
    final poster = ArtRoomSource(
      backdropUrl: null,
      posterUrl: c.posterUrl,
      seed: c.title,
      child: AnimatedSwitcher(
        duration: motion.duration(KMotion.crossfadeArt),
        child: _Poster(
          key: ValueKey('review-poster-${c.provider}-${c.extId}'),
          url: c.posterUrl,
          seed: c.title,
          height: height,
        ),
      ),
    );
    final align = wide ? TextAlign.start : TextAlign.center;
    final words = Column(
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Text(
          scored
              ? '${l.reviewIsItThis} ${reviewSureWord(l, c.score)}.'
              : l.reviewIsItThis,
          key: const ValueKey('review-question'),
          textAlign: align,
          style: theme.titleMedium?.copyWith(color: KColors.textSecondary),
        ),
        const SizedBox(height: 4),
        Semantics(
          header: true,
          child: Text(
            c.title,
            textAlign: align,
            style: wide ? theme.headlineLarge : theme.headlineMedium,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          [
            if (c.year != null) '${c.year}',
            c.extKind == 'movie' ? l.reviewWhyMovie : l.reviewWhySeries,
            if (c.originalTitle case final o? when o != c.title) o,
          ].join(' · '),
          textAlign: align,
          style: theme.bodyLarge?.copyWith(color: KColors.textSecondary),
        ),
        if (c.overview case final o? when wide)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              o,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.bodyMedium,
            ),
          ),
        const SizedBox(height: 12),
        _file(context, centred: !wide),
        if (switchTo != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              l.reviewSwitchKind(_kindLabel(l, switchTo)),
              key: ValueKey('review-switch-kind-${c.extId}'),
              textAlign: align,
              style: rowDetailStyle(context)
                  ?.copyWith(color: KColors.statusWarning),
            ),
          ),
        SizedBox(height: d.isTv ? 16 : 20),
        KButton(
          key: const ValueKey('review-confirm'),
          focusNode: _yes,
          autofocus: d.isTv,
          lens: true,
          expand: compact,
          busy: widget.busy,
          icon: Icons.check_rounded,
          label: l.reviewYes,
          onPressed: _busy ? null : _sayYes,
        ),
        const SizedBox(height: 10),
        _Why(
          whyKey: ValueKey('review-why-${c.extId}'),
          signals: reviewSignals(l, c.signals),
        ),
      ],
    );
    if (!wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: poster),
          const SizedBox(height: 18),
          words,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        poster,
        SizedBox(width: d.isTv ? 28 : 36),
        Expanded(child: words),
      ],
    );
  }

  /// Search by words and by a link: closed while there is something to say
  /// yes to.
  Widget _notFound(BuildContext context, {required bool open}) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final compact = d.isCompact(context);
    final found = _found;
    final pasted = _pasted;
    Widget quiet(String text, Key key) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text(text, key: key, style: rowDetailStyle(context)),
    );
    final year = SizedBox(
      width: 96,
      child: KField(
        fieldKey: const ValueKey('review-search-year'),
        label: l.reviewSearchYear,
        controller: _year,
        keyboardType: TextInputType.number,
        onSubmitted: (_) => _search(),
        gap: 12,
      ),
    );
    final go = KButton(
      key: const ValueKey('review-search'),
      label: l.reviewSearchButton,
      icon: Icons.search_rounded,
      onPressed: _busy ? null : _search,
    );
    final name = KField(
      fieldKey: const ValueKey('review-search-title'),
      label: l.reviewSearchField,
      controller: _title,
      onSubmitted: (_) => _search(),
      gap: 12,
    );
    return FormMore(
      rowKey: const ValueKey('review-not-found'),
      title: l.reviewNotFound,
      detail: l.reviewNotFoundHint,
      open: open,
      // Nothing to say yes to: the remote starts here.
      autofocus: open && KDensity.of(context).isTv,
      focusNode: open ? _yes : null,
      children: [
        // The title keeps the whole width of a phone.
        if (compact) ...[
          name,
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              year,
              const SizedBox(width: 12),
              // Its middle on the middle of the field, which is higher.
              Padding(padding: const EdgeInsets.only(bottom: 16), child: go),
            ],
          ),
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: name),
              const SizedBox(width: 12),
              year,
              const SizedBox(width: 12),
              Padding(padding: const EdgeInsets.only(bottom: 14), child: go),
            ],
          ),
        if (_searchError case final e?)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: CalmErrorText(e, style: rowDetailStyle(context)),
          ),
        if (found != null && found.isEmpty)
          quiet(l.reviewSearchNothing, const ValueKey('review-search-nothing')),
        if (found != null && found.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: _PosterRow(
              candidates: found,
              keyOf: (c) => ValueKey('review-found-${c.extId}'),
              onPick: _pick,
            ),
          ),
        // UI-012: a TMDB, TheTVDB, AniDB, MyAnimeList or Shikimori link or
        // id.
        KField(
          fieldKey: const ValueKey('review-paste-field'),
          label: l.reviewPasteTitle,
          hint: l.reviewPasteField,
          controller: _paste,
          keyboardType: TextInputType.url,
          onSubmitted: (_) => _lookup(),
          error: null,
          gap: 12,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              RowButton(
                key: const ValueKey('review-paste-clipboard'),
                label: l.reviewPasteFromClipboard,
                icon: Icons.content_paste_rounded,
                onPressed: _busy ? null : _pasteClipboard,
              ),
              const SizedBox(width: 6),
              if (compact)
                RowButton(
                  key: const ValueKey('review-paste-find'),
                  label: l.reviewPasteButton,
                  icon: Icons.search_rounded,
                  filled: true,
                  onPressed: _busy ? null : _lookup,
                )
              else
                KButton(
                  key: const ValueKey('review-paste-find'),
                  label: l.reviewPasteButton,
                  icon: Icons.link_rounded,
                  onPressed: _busy ? null : _lookup,
                ),
            ],
          ),
        ),
        if (_pasteError case final e?)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: CalmErrorText(
              e,
              textKey: const ValueKey('review-paste-error'),
              style: rowDetailStyle(context),
            ),
          ),
        if (pasted != null && !pasted.understood)
          quiet(l.reviewPasteUnknown, const ValueKey('review-paste-unknown'))
        else if (pasted != null && pasted.candidates.isEmpty)
          quiet(
            l.reviewPasteNothing(_sourceName(pasted.source!)),
            const ValueKey('review-paste-nothing'),
          )
        else if (pasted != null && pasted.candidates.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: _PosterRow(
              candidates: pasted.candidates,
              keyOf: (c) => ValueKey('review-pasted-${c.provider}-${c.extId}'),
              onPick: _pick,
            ),
          ),
        const SizedBox(height: 6),
      ],
    );
  }
}

/// Candidates beside each other: the poster, the title, the year.
class _PosterRow extends StatelessWidget {
  const _PosterRow({
    required this.candidates,
    required this.keyOf,
    required this.onPick,
  });

  final List<MatchCandidate> candidates;
  final Key Function(MatchCandidate c) keyOf;
  final ValueChanged<MatchCandidate> onPick;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final width = d.isTv ? 104.0 : (d.isCompact(context) ? 104.0 : 124.0);
    return FocusTraversalGroup(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, c) in candidates.indexed)
              Padding(
                padding: EdgeInsetsDirectional.only(start: i == 0 ? 0 : d.gap),
                child: KFocusable(
                  key: keyOf(c),
                  semanticLabel: l.reviewStripChoose(c.title),
                  lift: true,
                  radius: d.cardRadius * .5,
                  focusScale: d.focusScalePoster,
                  onActivate: () => onPick(c),
                  below: SizedBox(
                    width: width,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 9),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.titleSmall,
                          ),
                          Text(
                            [
                              if (c.year != null) '${c.year}',
                              if (c.score > 0 && c.signals.tier != 'id')
                                reviewSureWord(l, c.score),
                            ].join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: rowDetailStyle(context),
                          ),
                        ],
                      ),
                    ),
                  ),
                  builder: (context, _) => _Poster(
                    url: c.posterUrl,
                    seed: c.title,
                    height: width * 1.5,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// «Почему?» (UI-012): the signals behind the guess, each marked for or
/// against it, with the percent for the one who asks.
class _Why extends StatelessWidget {
  const _Why({required this.signals, required this.whyKey});

  final List<ReviewSignal> signals;
  final Key whyKey;

  @override
  Widget build(BuildContext context) {
    if (signals.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: FormMore(
        key: ValueKey(('why', whyKey)),
        rowKey: whyKey,
        title: context.l10n.reviewWhyButton,
        children: [
          Column(
            key: const ValueKey('review-why-signals'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final s in signals)
                Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        switch (s.good) {
                          true => Icons.check_rounded,
                          false => Icons.close_rounded,
                          null => Icons.info_outline_rounded,
                        },
                        size: 18,
                        color: switch (s.good) {
                          true => KColors.statusOk,
                          false => KColors.statusWarning,
                          null => KColors.textSecondary,
                        },
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          s.text,
                          style: rowDetailStyle(context)
                              ?.copyWith(color: KColors.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// «Исправить распознавание» of [item] on the review page; false when the
/// library has no inbox or the item has no work (the caller then shows
/// the plain fix dialog).
Future<bool> showReviewForItem(BuildContext context, LibraryItem item) async {
  final inbox = Services.read(context).reviewInbox;
  if (inbox == null) return false;
  final ReviewEntry? entry;
  try {
    entry = await inbox.entryFor(item.id);
  } catch (_) {
    return false;
  }
  final e = entry;
  if (e == null || !context.mounted) return false;
  final report = await Navigator.of(context).push(
    MaterialPageRoute<FixReport>(
      builder: (_) => ReviewEntryScreen(inbox: inbox, entry: e),
    ),
  );
  if (report != null && context.mounted) {
    FollowedItem.fixed(context, item.id, report);
  }
  return true;
}

/// META-034: the media card shows the candidates of a work the app is not
/// sure about (or found nothing for) right under its title, so the user
/// fixes it where it is open instead of going to Settings. One tap on a
/// candidate chooses it; «Верно» keeps the shown result; «Другое…» opens
/// the full review page (manual search, «Это не фильм»). Nothing is shown
/// for a sure or already decided recognition, or without an inbox.
class ReviewStrip extends StatefulWidget {
  const ReviewStrip({super.key, required this.itemId});
  final String itemId;

  @override
  State<ReviewStrip> createState() => _ReviewStripState();
}

class _ReviewStripState extends State<ReviewStrip> {
  ReviewInbox? _inbox;
  ReviewEntry? _entry;
  StreamSubscription<void>? _sub;
  bool _busy = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inbox = Services.of(context).reviewInbox;
    if (!identical(inbox, _inbox)) {
      _sub?.cancel();
      _inbox = inbox;
      _sub = inbox?.changes.listen((_) => _load());
      _load();
    }
  }

  @override
  void didUpdateWidget(ReviewStrip old) {
    super.didUpdateWidget(old);
    if (old.itemId != widget.itemId) _load();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final inbox = _inbox;
    ReviewEntry? e;
    try {
      e = await inbox?.inboxEntryFor(widget.itemId);
    } catch (_) {
      e = null;
    }
    if (mounted) setState(() => _entry = e);
  }

  Future<void> _act(Future<FixReport> Function() action, String done) async {
    if (_busy) return;
    setState(() => _busy = true);
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final report = await action();
      messenger?.showSnackBar(
        SnackBar(
          key: const ValueKey('review-done'),
          content: Text(reviewDoneText(l, done, report)),
        ),
      );
      if (!mounted) return;
      setState(() => _entry = null);
      FollowedItem.fixed(context, widget.itemId, report);
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text(l.reviewFolderFailed(errorTextOf(l, e)))),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inbox = _inbox;
    final e = _entry;
    if (inbox == null || e == null) return const SizedBox.shrink();
    final l = context.l10n;
    final d = KDensity.of(context);
    final others = e.candidates.where((c) => !c.current).take(5).toList();
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: KPanel(
        key: const ValueKey('review-strip'),
        padding: const EdgeInsets.all(16),
        borderRadius: BorderRadius.circular(d.panelRadius * .75),
        child: FocusTraversalGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                e.state == ReviewState.check
                    ? l.reviewStripCheck
                    : l.reviewStripManual,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (others.isNotEmpty) ...[
                const SizedBox(height: 14),
                _PosterRow(
                  candidates: others,
                  keyOf: (c) => ValueKey('review-strip-candidate-${c.extId}'),
                  onPick: (c) => _act(
                    () => inbox.choose(e.workId, c),
                    l.reviewDoneChosen(c.title),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  if (e.state == ReviewState.check)
                    KButton(
                      key: const ValueKey('review-strip-confirm'),
                      label: l.reviewConfirm,
                      icon: Icons.check_rounded,
                      onPressed: _busy
                          ? null
                          : () => _act(
                              () => inbox.confirm(e.workId),
                              l.reviewDoneConfirmed,
                            ),
                    ),
                  KButton(
                    key: const ValueKey('review-strip-more'),
                    label: l.reviewStripMore,
                    icon: Icons.search_rounded,
                    onPressed: _busy
                        ? null
                        : () async {
                            final report = await Navigator.of(context).push(
                              MaterialPageRoute<FixReport>(
                                builder: (_) =>
                                    ReviewEntryScreen(inbox: inbox, entry: e),
                              ),
                            );
                            if (report != null && context.mounted) {
                              FollowedItem.fixed(
                                context,
                                widget.itemId,
                                report,
                              );
                            }
                            _load();
                          },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What the home line counts (UI-043): only movies, only shows (and anime),
/// or both.
enum ReviewHomeKind { movies, shows, titles }

/// The words of the home line for [count] unsure [kind] items.
String reviewHomeLine(AppLocalizations l, ReviewHomeKind kind, int count) =>
    switch (kind) {
      ReviewHomeKind.movies => l.reviewHomeLineMovies(count),
      ReviewHomeKind.shows => l.reviewHomeLineShows(count),
      ReviewHomeKind.titles => l.reviewHomeLineTitles(count),
    };

/// The kind the home line names for [entries]; an anime film (item id
/// `m<work>`) counts as a movie.
ReviewHomeKind reviewHomeKind(Iterable<ReviewEntry> entries) {
  bool movie(ReviewEntry e) =>
      e.kind == 'movie' || (e.kind == 'anime' && e.itemId.startsWith('m'));
  final movies = entries.where(movie).length;
  if (movies == entries.length) return ReviewHomeKind.movies;
  return movies == 0 ? ReviewHomeKind.shows : ReviewHomeKind.titles;
}

/// META-034, UI-043: the one quiet line on the home screen while there is
/// something to check («3 фильма стоит проверить»); opens the review list.
/// Hidden when the inbox is empty: sure recognitions never ask anything,
/// and the list has no place in the navigation. It waits until the library
/// has settled: a first scan still settles some of its doubts itself.
class HomeReviewBanner extends StatefulWidget {
  const HomeReviewBanner({super.key});

  @override
  State<HomeReviewBanner> createState() => _HomeReviewBannerState();
}

class _HomeReviewBannerState extends State<HomeReviewBanner>
    with FirstFramePart, AutomaticKeepAliveClientMixin {
  ReviewInbox? _inbox;
  List<ReviewEntry> _entries = const [];
  StreamSubscription<void>? _sub;

  /// Once shown it stays: a later scan does not move the page.
  bool _shown = false;

  /// Nor does scrolling past it in Home's lazy list.
  @override
  bool get wantKeepAlive => true;

  /// Upper bound of one read: far more than an inbox ever holds.
  static const _limit = 5000;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inbox = Services.of(context).reviewInbox;
    if (!identical(inbox, _inbox)) {
      _sub?.cancel();
      _inbox = inbox;
      _sub = inbox?.changes.listen((_) => _load());
      _load();
    }
    if (inbox == null) partRead();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    List<ReviewEntry> entries;
    try {
      entries = await _inbox?.entries(limit: _limit) ?? const [];
    } catch (_) {
      entries = const [];
    }
    partRead();
    if (mounted) setState(() => _entries = entries);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final services = Services.of(context);
    return ValueListenableBuilder(
      valueListenable: services.recognitionStatus,
      builder: (context, _, _) => _line(context, services),
    );
  }

  Widget _line(BuildContext context, AppServices services) {
    final inbox = _inbox;
    final entries = _entries;
    _shown = entries.isNotEmpty && (_shown || services.librarySettled);
    if (inbox == null || !_shown) return const SizedBox.shrink();
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(d.pageInsets.left, 8, d.pageInsets.right, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: KButton(
          key: const ValueKey('home-review-banner'),
          label: reviewHomeLine(
            context.l10n,
            reviewHomeKind(entries),
            entries.length,
          ),
          icon: Icons.help_outline,
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ReviewInboxScreen(inbox: inbox),
            ),
          ),
        ),
      ),
    );
  }
}
