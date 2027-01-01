// SPDX-License-Identifier: MPL-2.0
//
// LIB-028: the grey card of a file on its way into the library, on every
// device; the small «Это „…“?» card right after a drop (nothing to press
// when it is right, BUG-009) and «Не то» — search and pick by hand.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../files/file_size.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/focusable.dart';
import 'live_uploads.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/work_page.dart' show WorkWaiting;

/// «Копируется с …» and the line below it of a card in [p].
(String, String?) liveUploadStatus(
  AppLocalizations l,
  Locale locale,
  LiveUpload u,
  LiveUploadProgress p,
) {
  final info = u.info.value;
  final device = u.local
      ? l.liveUploadThisDevice
      : (info.deviceName.isEmpty ? '—' : info.deviceName);
  switch (p.state) {
    case LiveUploadState.waiting:
      return (l.liveUploadWaiting(device), _bytes(l, locale, p));
    case LiveUploadState.copying:
      final parts = [
        ?_bytes(l, locale, p),
        if (p.rate > 0) l.liveUploadSpeed(fileSize(l, locale, p.rate)),
        if (p.eta case final eta?) liveUploadEta(l, eta),
      ];
      return (
        l.liveUploadFrom(device, '${p.percent}'),
        parts.isEmpty ? null : parts.join(' · '),
      );
    case LiveUploadState.verifying:
      return (l.liveUploadVerifying, _bytes(l, locale, p));
    case LiveUploadState.paused:
      return (l.liveUploadPaused, _bytes(l, locale, p));
    case LiveUploadState.offline:
      return (l.liveUploadOffline(device), _bytes(l, locale, p));
    case LiveUploadState.done:
      return (l.liveUploadAdding, null);
    case LiveUploadState.failed:
      return (l.liveUploadFailed, null);
    case LiveUploadState.cancelled:
      return (l.liveUploadCancelled, null);
  }
}

String? _bytes(AppLocalizations l, Locale locale, LiveUploadProgress p) =>
    p.size <= 0
    ? null
    : l.liveUploadBytes(
        fileSize(l, locale, p.done),
        fileSize(l, locale, p.size),
      );

/// «ещё 20 с», «ещё 4 мин», «ещё 1 ч 5 мин».
String liveUploadEta(AppLocalizations l, Duration eta) {
  final s = eta.inSeconds;
  if (s < 60) return l.liveUploadEtaSeconds(s < 1 ? 1 : s);
  if (s < 3600) return l.liveUploadEtaMinutes((s / 60).ceil());
  return l.liveUploadEtaHours(s ~/ 3600, (s % 3600) ~/ 60);
}

/// What the card is called: the guess, else the file's name.
String liveUploadTitle(LiveUploadInfo info) =>
    info.guess.isEmpty ? info.name : info.guess.title;

/// The line under the title: the year, or the season and episode.
String liveUploadSubtitle(AppLocalizations l, LiveUploadInfo info) {
  final g = info.guess;
  if (info.kind == LiveUploadKind.series &&
      g.season != null &&
      g.episode != null) {
    return l.liveUploadEpisode(g.season!, g.episode!);
  }
  return g.year?.toString() ?? '';
}

/// Whether this device may cancel [u]: the device that copies, or an
/// administrator (any profile that is not a restricted kid's).
bool canCancelLiveUpload(BuildContext context, LiveUpload u) =>
    u.local || !Services.read(context).profileControl.restricted;

/// The grey card in a library grid: as wide as a poster, the art grey and
/// see-through, a live bar and the status; it cannot be opened until it is
/// copied. Repaints on its own notifiers only.
class LiveUploadCard extends StatelessWidget {
  const LiveUploadCard({super.key, required this.upload, required this.width});

  final LiveUpload upload;
  final double width;

  void _tap(BuildContext context) {
    final l = context.l10n;
    // Not yet; and how much there is of it, how long it will take.
    final (_, detail) = liveUploadStatus(
      l,
      Localizations.localeOf(context),
      upload,
      upload.progress.value,
    );
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text([l.liveUploadUnavailable, ?detail].join('\n'))),
      );
  }

  Future<void> _menu(BuildContext context, Offset at) async {
    if (!canCancelLiveUpload(context, upload)) return;
    final l = context.l10n;
    final live = Services.read(context).liveUploads;
    final pick = await showLongPressMenu<bool>(
      context,
      label: liveUploadTitle(upload.info.value),
      sectionTitles: [liveUploadTitle(upload.info.value)],
      origin: at,
      anchor: at & Size.zero,
      sections: [
        [
          LongPressMenuAction(
            key: ValueKey('live-upload-cancel-${upload.id}'),
            value: true,
            icon: Icons.close_rounded,
            label: l.liveUploadCancel,
            destructive: true,
          ),
        ],
      ],
    );
    if (pick == true) await live.cancel(upload);
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    return ValueListenableBuilder<LiveUploadInfo>(
      valueListenable: upload.info,
      builder: (context, info, _) {
        final title = liveUploadTitle(info);
        return SizedBox(
          width: width,
          child: Column(
            key: ValueKey('live-upload-${upload.id}'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              KFocusable(
                onActivate: () => _tap(context),
                onContextMenu: (at) => unawaited(_menu(context, at)),
                focusScale: d.focusScalePoster,
                semanticLabel: title,
                builder: (context, _) => AspectRatio(
                  aspectRatio: 2 / 3,
                  child: ValueListenableBuilder<LiveUploadProgress>(
                    valueListenable: upload.progress,
                    builder: (context, p, _) {
                      final done = p.state == LiveUploadState.done;
                      final (status, detail) = liveUploadStatus(
                        l,
                        locale,
                        upload,
                        p,
                      );
                      final stands =
                          p.state == LiveUploadState.offline ||
                          p.state == LiveUploadState.paused;
                      final failed =
                          p.state == LiveUploadState.failed ||
                          p.state == LiveUploadState.cancelled;
                      final art = Artwork(
                        url: info.guess.posterUrl,
                        seed: upload.id,
                        style: ArtStyle.poster,
                        // The caption below names it.
                        title: info.guess.posterUrl == null ? null : title,
                      );
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          _FillingArt(
                            share: done ? 1 : p.fraction ?? 0,
                            art: art,
                          ),
                          if (!done)
                            // Clear of the words at the foot.
                            Align(
                              alignment: const Alignment(0, -.4),
                              child: ThingPicture(
                                key: ValueKey('live-upload-ring-${upload.id}'),
                                size: 48,
                                icon: failed
                                    ? Icons.priority_high_rounded
                                    : stands
                                    ? Icons.pause_rounded
                                    : Icons.arrow_upward_rounded,
                                tone: failed ? KColors.statusProblem : null,
                                busy: !stands && !failed && p.fraction == null,
                                progress: p.fraction ?? (stands ? 0 : null),
                              ),
                            ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: Container(
                              padding: const EdgeInsets.fromLTRB(
                                10,
                                26,
                                10,
                                10,
                              ),
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.transparent,
                                    KColors.scrimStrong,
                                  ],
                                ),
                              ),
                              // How far and from where: nothing else is read
                              // at this size. The bytes and the time left are
                              // for screen readers and the window of a tap.
                              child: Text(
                                status,
                                key: ValueKey(
                                  'live-upload-status-${upload.id}',
                                ),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                semanticsLabel: detail == null
                                    ? status
                                    : '$status. $detail',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: KColors.onArt,
                                  height: 1.25,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
              SizedBox(height: d.isTv ? 10 : 8),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: KColors.textSecondary,
                ),
              ),
              Text(
                liveUploadSubtitle(l, info),
                maxLines: 1,
                style: theme.textTheme.labelSmall,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The poster comes in with the copy (DSN-054): what is here already is in
/// its own light, from the bottom up, what is not is a shade of it.
class _FillingArt extends StatelessWidget {
  const _FillingArt({required this.share, required this.art});

  /// 0..1.
  final double share;
  final Widget art;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: share.clamp(0.0, 1.0)),
    duration: PaMotion.of(context).duration(const Duration(milliseconds: 300)),
    builder: (context, v, child) => Stack(
      fit: StackFit.expand,
      children: [
        child!,
        if (v < 1)
          Align(
            alignment: Alignment.topCenter,
            child: FractionallySizedBox(
              heightFactor: 1 - v,
              widthFactor: 1,
              child: ColoredBox(color: KColors.bgBase.withValues(alpha: .72)),
            ),
          ),
      ],
    ),
    child: art,
  );
}

/// The grey cards of one library page, in the page's grid (before its
/// items: new things first). While it shows cards this app watches, so the
/// devices that copy send 10 updates a second.
class LiveUploadsSliver extends StatefulWidget {
  const LiveUploadsSliver({
    super.key,
    required this.shows,
    required this.gridDelegate,
    required this.padding,
  });

  /// The TV shows page (else movies).
  final bool shows;
  final SliverGridDelegate gridDelegate;
  final EdgeInsets padding;

  @override
  State<LiveUploadsSliver> createState() => _LiveUploadsSliverState();
}

class _LiveUploadsSliverState extends State<LiveUploadsSliver> {
  LiveUploads? _live;
  var _watching = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final live = Services.of(context).liveUploads;
    if (!identical(live, _live)) {
      _watch(false);
      _live = live;
    }
  }

  void _watch(bool on) {
    if (on == _watching) return;
    _watching = on;
    if (on) {
      _live?.addWatcher();
    } else {
      _live?.removeWatcher();
    }
  }

  @override
  void dispose() {
    _watch(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final live = _live!;
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final cards = live.forPage(shows: widget.shows);
        _watch(cards.isNotEmpty);
        if (cards.isEmpty) return const SliverToBoxAdapter(child: SizedBox());
        return SliverPadding(
          padding: widget.padding,
          sliver: SliverGrid(
            gridDelegate: widget.gridDelegate,
            delegate: SliverChildBuilderDelegate(
              (context, i) => LayoutBuilder(
                builder: (context, c) => LiveUploadCard(
                  key: ValueKey(cards[i].id),
                  upload: cards[i],
                  width: c.maxWidth,
                ),
              ),
              childCount: cards.length,
            ),
          ),
        );
      },
    );
  }
}

// --- the guess right after a drop -------------------------------------------

/// «Это „Дюна: Часть вторая“ (2024)?» with its poster: shown for a few
/// seconds after a drop; nothing to press when it is right. [extra] is
/// the line of LIB-027 (where it goes).
void showLiveUploadGuess(BuildContext context, LiveUpload u, String extra) {
  final l = context.l10n;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        key: const ValueKey('live-upload-guess'),
        duration: const Duration(seconds: 8),
        // Goes away by itself: no answer is an answer (BUG-009).
        persist: false,
        content: _GuessContent(upload: u, extra: extra),
        action: SnackBarAction(
          key: const ValueKey('live-upload-not-this'),
          label: l.liveUploadNotThis,
          onPressed: () {
            if (context.mounted) {
              unawaited(showLiveUploadPicker(context, u));
            }
          },
        ),
      ),
    );
}

class _GuessContent extends StatelessWidget {
  const _GuessContent({required this.upload, required this.extra});

  final LiveUpload upload;
  final String extra;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ValueListenableBuilder<LiveUploadInfo>(
      valueListenable: upload.info,
      builder: (context, info, _) {
        final g = info.guess;
        final question = g.year == null
            ? l.liveUploadGuess(liveUploadTitle(info))
            : l.liveUploadGuessYear(liveUploadTitle(info), '${g.year}');
        return Row(
          children: [
            SizedBox(
              width: 36,
              height: 54,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  KDensity.of(context).cardRadius / 2,
                ),
                child: Artwork(
                  url: g.posterUrl,
                  seed: upload.id,
                  style: ArtStyle.poster,
                  title: liveUploadTitle(info),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    question,
                    key: const ValueKey('live-upload-guess-text'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (extra.isNotEmpty)
                    Text(
                      extra,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// «Не то»: search by title and year and pick what it is.
Future<void> showLiveUploadPicker(BuildContext context, LiveUpload u) async {
  final live = Services.read(context).liveUploads;
  final picked = await showKForm<LiveUploadCandidate>(
    context: context,
    builder: (_) => _PickerDialog(upload: u, live: live),
  );
  if (picked != null) await live.correct(u, picked);
}

class _PickerDialog extends StatefulWidget {
  const _PickerDialog({required this.upload, required this.live});

  final LiveUpload upload;
  final LiveUploads live;

  @override
  State<_PickerDialog> createState() => _PickerDialogState();
}

class _PickerDialogState extends State<_PickerDialog> {
  late final _title = TextEditingController(
    text: liveUploadTitle(widget.upload.info.value),
  );
  late final _year = TextEditingController(
    text: widget.upload.info.value.guess.year?.toString() ?? '',
  );
  List<LiveUploadCandidate>? _found;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  @override
  void dispose() {
    _title.dispose();
    _year.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    setState(() => _busy = true);
    List<LiveUploadCandidate> found;
    try {
      found = await widget.live.link.search(
        widget.upload.info.value.kind,
        _title.text.trim(),
        int.tryParse(_year.text.trim()),
      );
    } catch (_) {
      found = const [];
    }
    if (mounted) {
      setState(() {
        _found = found;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final found = _found;
    return FormWindow(
      key: const ValueKey('live-upload-picker'),
      title: l.liveUploadPickTitle,
      lead: widget.upload.info.value.name,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: KField(
                fieldKey: const ValueKey('live-upload-picker-title'),
                label: l.liveUploadSearchLabel,
                controller: _title,
                autofocus: true,
                onSubmitted: (_) => unawaited(_search()),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 84,
              child: KField(
                label: l.liveUploadSearchYear,
                controller: _year,
                keyboardType: TextInputType.number,
                onSubmitted: (_) => unawaited(_search()),
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(top: 27),
              child: RowButton(
                key: const ValueKey('live-upload-picker-search'),
                label: l.liveUploadSearch,
                icon: Icons.search_rounded,
                filled: true,
                onPressed: _busy ? null : () => unawaited(_search()),
              ),
            ),
          ],
        ),
        if (found == null)
          WorkWaiting(
            rows: 4,
            label: l.searchWaiting,
            picture: const Size(44, 66),
          )
        else if (found.isEmpty)
          FormNote(l.liveUploadNoResults, icon: Icons.search_off_rounded)
        else
          for (final (i, c) in found.indexed)
            FormOutset(
              child: ThingRow(
                key: ValueKey('live-upload-candidate-$i'),
                autofocus: i == 0 && d.isTv,
                picture: ThingPicture(
                  icon: Icons.movie_outlined,
                  url: c.posterUrl,
                  seed: c.tmdbId?.toString() ?? c.title,
                  aspect: 2 / 3,
                  size: 66,
                ),
                title: c.title,
                detail: c.year?.toString(),
                trailing: const RowChevron(),
                onTap: () => Navigator.of(context).pop(c),
              ),
            ),
      ],
    );
  }
}
