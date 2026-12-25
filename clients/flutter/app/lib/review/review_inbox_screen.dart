// SPDX-License-Identifier: MPL-2.0
//
// The review inbox «На проверку» (META-016): recognitions the app is not
// sure about (a result shown with a «проверьте» mark) and files no result
// fitted. Each entry shows its candidates with posters and a short
// «почему» line from the match explanation; the user answers «Верно»,
// picks another candidate, searches by title and year, or says it is not
// a movie. Kept simple on purpose: the redesign comes later (DSN).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassLevel;

import '../errors/friendly_errors.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/followed_item.dart';
import '../services/app_services.dart';
import '../start/first_frame.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork_image.dart';
import '../widgets/focusable.dart';
import '../widgets/settings_tiles.dart';
import 'field_sources.dart';
import 'folder_rules_section.dart';
import 'knowledge_section.dart';
import '../widgets/empty_art.dart';
import '../widgets/calm_error.dart';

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final e = await widget.inbox.entries();
    if (mounted) setState(() => _entries = e);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final entries = _entries;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          l.reviewInboxTitle,
          style: Theme.of(context).textTheme.titleLarge,
        ),
      ),
      body: entries == null
          ? const Center(child: CircularProgressIndicator())
          : entries.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  l.reviewInboxEmpty,
                  key: const ValueKey('review-inbox-empty'),
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: entries.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, i) => _EntryRow(
                entry: entries[i],
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReviewEntryScreen(
                        inbox: widget.inbox,
                        entry: entries[i],
                      ),
                    ),
                  );
                  _load();
                },
              ),
            ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.entry, required this.onTap});
  final ReviewEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final shown = entry.current;
    final why = switch (entry.signals ?? shown?.signals) {
      final s? => reviewWhy(l, s),
      null => '',
    };
    final check = entry.state == ReviewState.check;
    return KFocusable(
      key: ValueKey('review-entry-${entry.workId}'),
      onActivate: onTap,
      focusScale: 1.0,
      light: false,
      radius: KDensity.of(context).panelRadius * .75,
      semanticLabel: entry.title,
      // DSN-030: a row of glass, the poster with the card radius.
      builder: (context, focused) => PaGlass(
        level: PaGlassLevel.thin,
        padding: const EdgeInsets.all(10),
        borderRadius: BorderRadius.circular(
          KDensity.of(context).panelRadius * .75,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Poster(url: entry.posterUrl ?? shown?.posterUrl, width: 56),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: ExcludeSemantics(
                          child: Text(
                            entry.title,
                            style: theme.textTheme.titleMedium,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _StateChip(check: check),
                    ],
                  ),
                  if (entry.localTitle != entry.title ||
                      entry.samplePath.isNotEmpty)
                    Text(
                      entry.samplePath.isEmpty
                          ? entry.localTitle
                          : entry.samplePath,
                      style: theme.textTheme.labelSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  Text(
                    [
                      l.reviewFiles(entry.files),
                      if (entry.confidence case final c? when check)
                        l.reviewConfidence((c * 100).round()),
                    ].join(' · '),
                    style: theme.textTheme.labelSmall,
                  ),
                  if (why.isNotEmpty)
                    Text(
                      why,
                      style: theme.textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: KColors.textTertiary),
          ],
        ),
      ),
    );
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip({required this.check});
  final bool check;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    // DSN-030: a v2 capsule, tinted by the state.
    final color = check ? KColors.statusWarning : KColors.textTertiary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .16),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        check ? l.reviewStateCheck : l.reviewStateManual,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: KColors.textPrimary),
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({required this.url, required this.width});
  final String? url;
  final double width;

  @override
  Widget build(BuildContext context) {
    final u = url;
    final radius = BorderRadius.circular(KDensity.of(context).cardRadius / 2);
    final placeholder = ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        width: width,
        height: width * 1.5,
        child: const EmptyArtImage(EmptyArt.library, height: 48),
      ),
    );
    if (u == null) return placeholder;
    return ClipRRect(
      borderRadius: radius,
      child: Image(
        image: artworkProvider(u, width: decodeWidth(context, width)),
        width: width,
        height: width * 1.5,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

/// One work: its candidates, manual search and the answers. Also the
/// «Исправить распознавание» page of an item ([showReviewForItem]).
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
  late final _title = TextEditingController(text: widget.entry.localTitle);
  late final _year = TextEditingController(
    text: widget.entry.year?.toString() ?? '',
  );
  final _paste = TextEditingController();
  List<MatchCandidate>? _found;
  IdLookup? _pasted;
  String? _error;
  String? _pasteError;
  bool _busy = false;

  ReviewEntry get _e => widget.entry;

  @override
  void dispose() {
    _title.dispose();
    _year.dispose();
    _paste.dispose();
    super.dispose();
  }

  Future<void> _act(Future<FixReport?> Function() action, String done) async {
    if (_busy) return;
    setState(() => _busy = true);
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    try {
      final report = await action();
      final text = report == null
          ? done
          : [done, reviewReportText(l, report)].join('\n');
      messenger?.showSnackBar(
        SnackBar(
          key: const ValueKey('review-done'),
          content: Text(text.trim()),
        ),
      );
      nav.pop(report);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// UI-012: what a pasted id or link names.
  Future<void> _lookup() async {
    final text = _paste.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _pasteError = null;
    });
    try {
      final r = await widget.inbox.lookup(_e.workId, text);
      if (mounted) setState(() => _pasted = r);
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
      if (mounted) setState(() => _busy = false);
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
      _busy = true;
      _error = null;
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
          () => _error = context.l10n.reviewSearchFailed(
            errorTextOf(context.l10n, e),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _choose(MatchCandidate c) {
    final l = context.l10n;
    if (c.current) {
      _act(() => widget.inbox.confirm(_e.workId), l.reviewDoneConfirmed);
    } else {
      _act(
        () => widget.inbox.choose(_e.workId, c),
        l.reviewDoneChosen(c.title),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final shown = _e.current;
    final found = _found;
    return Scaffold(
      appBar: AppBar(title: Text(_e.title, style: theme.textTheme.titleLarge)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_e.samplePath.isNotEmpty)
            Text(
              _e.samplePath,
              key: const ValueKey('review-sample-path'),
              style: theme.textTheme.labelSmall,
            ),
          Text(l.reviewFiles(_e.files), style: theme.textTheme.labelSmall),
          const SizedBox(height: 4),
          // UI-012: a choice covers the whole group and teaches its folder.
          Text(
            l.reviewApplyHint(_e.files),
            key: const ValueKey('review-apply-hint'),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          if (shown != null) ...[
            Text(l.reviewShownNow, style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            _CandidateCard(
              candidate: shown,
              action: l.reviewConfirm,
              actionKey: const ValueKey('review-confirm'),
              primary: true,
              onAction: _busy ? null : () => _choose(shown),
            ),
            const SizedBox(height: 16),
          ],
          // META-043: which source gave which field of the card.
          FieldSourcesSection(itemId: _e.itemId),
          Text(l.reviewCandidates, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          if (_e.candidates.where((c) => !c.current).isEmpty)
            Text(l.reviewNoCandidates, style: theme.textTheme.bodySmall),
          for (final c in _e.candidates.where((c) => !c.current))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _CandidateCard(
                candidate: c,
                workKind: _e.kind,
                action: l.reviewChoose,
                actionKey: ValueKey('review-choose-${c.extId}'),
                onAction: _busy ? null : () => _choose(c),
              ),
            ),
          // UI-012: a TMDB, TheTVDB, AniDB, MyAnimeList or Shikimori link
          // or id.
          const SizedBox(height: 16),
          Text(l.reviewPasteTitle, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('review-paste-field'),
                  controller: _paste,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(labelText: l.reviewPasteField),
                  onSubmitted: (_) => _lookup(),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                key: const ValueKey('review-paste-clipboard'),
                tooltip: l.reviewPasteFromClipboard,
                icon: const Icon(Icons.content_paste),
                onPressed: _busy ? null : _pasteClipboard,
              ),
              const SizedBox(width: 4),
              KButton(
                key: const ValueKey('review-paste-find'),
                label: l.reviewPasteButton,
                icon: Icons.link,
                onPressed: _busy ? null : _lookup,
              ),
            ],
          ),
          if (_pasteError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: CalmErrorText(
                _pasteError!,
                textKey: const ValueKey('review-paste-error'),
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (_pasted case final p?) ...[
            const SizedBox(height: 8),
            if (!p.understood)
              Text(
                l.reviewPasteUnknown,
                key: const ValueKey('review-paste-unknown'),
                style: theme.textTheme.bodySmall,
              )
            else if (p.candidates.isEmpty)
              Text(
                l.reviewPasteNothing(_sourceName(p.source!)),
                key: const ValueKey('review-paste-nothing'),
                style: theme.textTheme.bodySmall,
              ),
            for (final c in p.candidates)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _CandidateCard(
                  candidate: c,
                  workKind: _e.kind,
                  action: l.reviewChoose,
                  actionKey: ValueKey('review-pasted-${c.provider}-${c.extId}'),
                  onAction: _busy ? null : () => _choose(c),
                ),
              ),
          ],
          const SizedBox(height: 16),
          Text(l.reviewSearchTitle, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('review-search-title'),
                  controller: _title,
                  decoration: InputDecoration(labelText: l.reviewSearchField),
                  onSubmitted: (_) => _search(),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 90,
                child: TextField(
                  key: const ValueKey('review-search-year'),
                  controller: _year,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: l.reviewSearchYear),
                  onSubmitted: (_) => _search(),
                ),
              ),
              const SizedBox(width: 8),
              KButton(
                key: const ValueKey('review-search'),
                label: l.reviewSearchButton,
                icon: Icons.search,
                onPressed: _busy ? null : _search,
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: CalmErrorText(_error!, style: theme.textTheme.bodySmall),
            ),
          if (found != null) ...[
            const SizedBox(height: 8),
            if (found.isEmpty)
              Text(
                l.reviewSearchNothing,
                key: const ValueKey('review-search-nothing'),
                style: theme.textTheme.bodySmall,
              ),
            for (final c in found)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _CandidateCard(
                  candidate: c,
                  workKind: _e.kind,
                  action: l.reviewChoose,
                  actionKey: ValueKey('review-found-${c.extId}'),
                  onAction: _busy ? null : () => _choose(c),
                ),
              ),
          ],
          // META-035: type, numbering and the folder rule.
          const SizedBox(height: 24),
          FolderRulesSection(
            inbox: widget.inbox,
            itemId: _e.itemId,
            onKindChanged: () {
              if (mounted) Navigator.of(context).pop(true);
            },
          ),
          // LIB-014: NFO and the id in the folder name.
          const SizedBox(height: 24),
          KnowledgeSection(inbox: widget.inbox, itemId: _e.itemId),
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerLeft,
            child: KButton(
              key: const ValueKey('review-not-media'),
              label: l.reviewNotMedia,
              icon: Icons.block,
              onPressed: _busy
                  ? null
                  : () => _act(() async {
                      await widget.inbox.notMedia(_e.workId);
                      return null;
                    }, l.reviewDoneNotMedia),
            ),
          ),
          const SizedBox(height: 4),
          Text(l.reviewNotMediaHint, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _CandidateCard extends StatelessWidget {
  const _CandidateCard({
    required this.candidate,
    required this.action,
    required this.actionKey,
    required this.onAction,
    this.workKind,
    this.primary = false,
  });

  final MatchCandidate candidate;
  final String action;
  final Key actionKey;
  final VoidCallback? onAction;

  /// The work's type: a candidate of another one says what it becomes.
  final String? workKind;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final c = candidate;
    final why = reviewWhy(l, c.signals);
    final signals = reviewSignals(l, c.signals);
    final scored = c.score > 0 && c.signals.tier != 'id';
    final switchTo = switch (workKind) {
      final k? => reviewKindAfter(k, c),
      null => null,
    };
    final meta = [
      if (scored) l.reviewConfidence((c.score * 100).round()),
      if (c.year != null) '${c.year}',
      c.extKind == 'movie' ? l.reviewWhyMovie : l.reviewWhySeries,
      if (c.originalTitle != null && c.originalTitle != c.title)
        c.originalTitle!,
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: KColors.overlay(.05),
        borderRadius: BorderRadius.circular(
          KDensity.of(context).panelRadius * .75,
        ),
        border: primary ? Border.all(color: theme.colorScheme.primary) : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Poster(url: c.posterUrl, width: 64),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.title, style: theme.textTheme.titleMedium),
                Text(meta, style: theme.textTheme.labelSmall),
                if (why.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(why, style: theme.textTheme.bodySmall),
                  ),
                if (c.overview != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      c.overview!,
                      style: theme.textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (switchTo != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      l.reviewSwitchKind(_kindLabel(l, switchTo)),
                      key: ValueKey('review-switch-kind-${c.extId}'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: KColors.statusWarning,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                _ActionsWithWhy(
                  whyKey: ValueKey('review-why-${c.extId}'),
                  signals: signals,
                  action: KButton(
                    key: actionKey,
                    label: action,
                    icon: primary ? Icons.check : null,
                    primary: primary,
                    onPressed: onAction,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The action of a candidate and «Почему?» (UI-012): the signals behind
/// its score, each marked for or against it.
class _ActionsWithWhy extends StatefulWidget {
  const _ActionsWithWhy({
    required this.action,
    required this.signals,
    required this.whyKey,
  });

  final Widget action;
  final List<ReviewSignal> signals;
  final Key whyKey;

  @override
  State<_ActionsWithWhy> createState() => _ActionsWithWhyState();
}

class _ActionsWithWhyState extends State<_ActionsWithWhy> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            widget.action,
            if (widget.signals.isNotEmpty)
              KButton(
                key: widget.whyKey,
                label: context.l10n.reviewWhyButton,
                icon: _open ? Icons.expand_less : Icons.help_outline,
                onPressed: () => setState(() => _open = !_open),
              ),
          ],
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              key: const ValueKey('review-why-signals'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final s in widget.signals)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          switch (s.good) {
                            true => Icons.check_circle_outline,
                            false => Icons.error_outline,
                            null => Icons.info_outline,
                          },
                          size: 16,
                          color: switch (s.good) {
                            true => KColors.statusOk,
                            false => KColors.statusWarning,
                            null => KColors.textTertiary,
                          },
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(s.text, style: theme.textTheme.bodySmall),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
      ],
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
          content: Text('$done\n${reviewReportText(l, report)}'.trim()),
        ),
      );
      if (!mounted) return;
      setState(() => _entry = null);
      FollowedItem.fixed(context, widget.itemId, report);
    } catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text('$e')));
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
    final theme = Theme.of(context);
    final others = e.candidates.where((c) => !c.current).take(5).toList();
    return Container(
      key: const ValueKey('review-strip'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: KColors.overlay(.05),
        borderRadius: BorderRadius.circular(
          KDensity.of(context).panelRadius * .75,
        ),
        border: Border.all(color: KColors.statusWarning.withValues(alpha: .6)),
      ),
      child: FocusTraversalGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.help_outline,
                  size: 18,
                  color: KColors.statusWarning,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    e.state == ReviewState.check
                        ? l.reviewStripCheck
                        : l.reviewStripManual,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            if (others.isNotEmpty) ...[
              const SizedBox(height: 10),
              SizedBox(
                height: 150,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  itemCount: others.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (context, i) {
                    final c = others[i];
                    return KFocusable(
                      key: ValueKey('review-strip-candidate-${c.extId}'),
                      semanticLabel: l.reviewStripChoose(c.title),
                      onActivate: _busy
                          ? null
                          : () => _act(
                              () => inbox.choose(e.workId, c),
                              l.reviewDoneChosen(c.title),
                            ),
                      builder: (context, focused) => SizedBox(
                        width: 84,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _Poster(url: c.posterUrl, width: 72),
                            const SizedBox(height: 4),
                            Text(
                              c.year == null
                                  ? c.title
                                  : '${c.title} (${c.year})',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                if (e.state == ReviewState.check)
                  KButton(
                    key: const ValueKey('review-strip-confirm'),
                    label: l.reviewConfirm,
                    icon: Icons.check,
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
                  icon: Icons.search,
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
                            FollowedItem.fixed(context, widget.itemId, report);
                          }
                          _load();
                        },
                ),
              ],
            ),
          ],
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
/// and the list has no place in the navigation.
class HomeReviewBanner extends StatefulWidget {
  const HomeReviewBanner({super.key});

  @override
  State<HomeReviewBanner> createState() => _HomeReviewBannerState();
}

class _HomeReviewBannerState extends State<HomeReviewBanner>
    with FirstFramePart {
  ReviewInbox? _inbox;
  List<ReviewEntry> _entries = const [];
  StreamSubscription<void>? _sub;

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
    final inbox = _inbox;
    final entries = _entries;
    if (inbox == null || entries.isEmpty) return const SizedBox.shrink();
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
