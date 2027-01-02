// SPDX-License-Identifier: MPL-2.0
//
// MUS-018: the book player — cover, the chapter and where in it, ±30 s,
// previous and next chapter, the speed (0.5–3×), the sleep timer (minutes
// or «до конца главы») and the chapter list.
//
// DSN-054: the page is the one of music ([PlayingStage]): the cover lights
// the room, the chapters open beside it, the page grows out of the mini
// player. The speed is a line that is heard while it moves.

import 'dart:async';

import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show PlayingLine, PlayingStage, StageWord;

import '../../features/audiobooks/audiobook_service.dart';
import '../../integration/player.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../shell/film_route.dart';
import '../../theme/kinolune_theme.dart';
import '../../tv_mode/tv_input_signal.dart';
import '../../widgets/artwork.dart';
import '../../widgets/format.dart';
import '../../widgets/glass_pill.dart' show FilterPill;
import '../../widgets/k_overlays.dart';
import '../../widgets/k_slider.dart';
import '../music/music_widgets.dart' show TrackRow;
import '../music/player_covers.dart' show PlayingRoom;

const _bookOrigin = 'book-player';

/// Opens the book player over everything; from the mini player ([cover] and
/// [body] of it) it grows out of the capsule.
void openBookPlayer(
  BuildContext context, {
  BuildContext? cover,
  BuildContext? body,
}) {
  final service = Services.read(context).audiobooks;
  FilmOrigin.mark(
    cover,
    _bookOrigin,
    radius: 26,
    within: body,
    withinRadius: 36,
    art: (_) => PlayingBookArt(service: service),
  );
  Navigator.of(context, rootNavigator: true).push(
    filmRoute(
      context,
      _bookOrigin,
      (_) => const BookPlayerScreen(),
      pull: true,
    ),
  );
}

/// The seed of the cover drawn for the open book: the one it has on the
/// shelf.
String openBookSeed(AudiobookService service) {
  final open = service.player.book;
  if (open == null) return '';
  for (final b in service.books) {
    if (b.key == open.key && b.title == open.title) return b.id;
  }
  return open.key ?? open.title;
}

/// The cover of the open book.
class PlayingBookArt extends StatelessWidget {
  const PlayingBookArt({super.key, required this.service, this.named = false});

  final AudiobookService service;

  /// The title stands on a drawn cover: large ones only.
  final bool named;

  @override
  Widget build(BuildContext context) {
    final book = service.player.book;
    return Artwork(
      url: book?.artworkUri,
      seed: openBookSeed(service),
      style: ArtStyle.album,
      title: named ? book?.title : null,
    );
  }
}

/// `1.25` for 1.25, `2` for 2.0.
String speedLabel(double s) {
  final t = s.toStringAsFixed(2);
  return t.replaceFirst(RegExp(r'\.?0+$'), '');
}

/// «1.25×», with the comma of the languages that write «1,25×» (BUG-442).
String speedText(AppLocalizations l, double s) =>
    l.audiobookSpeedValue(NumberFormat('0.##', l.localeName).format(s));

/// The minutes the sleep timer offers.
const sleepMinutes = [5, 10, 15, 30, 45, 60];

class BookPlayerScreen extends StatefulWidget {
  const BookPlayerScreen({super.key});

  @override
  State<BookPlayerScreen> createState() => _BookPlayerScreenState();
}

class _BookPlayerScreenState extends State<BookPlayerScreen> {
  bool _chapters = false;

  /// The page is laid out anew as the chapters come and go, and the remote
  /// would be on «Pause» (BUG-815).
  final _opener = FocusNode(debugLabel: 'book-chapters');

  void _showChapters(bool on) {
    setState(() => _chapters = on);
    // The list takes the remote itself.
    if (on || !KDensity.of(context).isTv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _opener.requestFocus();
    });
  }

  /// Ticks the sleep countdown.
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final s = Services.read(context).audiobooks.player;
      if (mounted && s.sleepTimer?.duration != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _opener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final service = Services.of(context).audiobooks;
    final player = service.player;
    // «Back» closes the chapters first, then the page.
    return PopScope(
      canPop: !_chapters,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _showChapters(false);
      },
      child: Scaffold(
        key: const ValueKey('book-player'),
        body: ListenableBuilder(
          listenable: player,
          builder: (context, _) => player.book == null
              ? const SizedBox.shrink()
              : _stage(context, service, player),
        ),
      ),
    );
  }

  Widget _stage(
    BuildContext context,
    AudiobookService service,
    BookPlayerController player,
  ) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final book = player.book!;
    final chapters = player.chapters;
    final i = player.chapterIndex;
    final (start, end) = player.chapterBounds(i);
    final length = (end - start).clamp(0, 1 << 40);
    final inChapter = (player.position.inMilliseconds - start).clamp(0, length);
    final chapterTitle = chapters[i].title ?? l.audiobookChapter(i + 1);
    final left =
        player.duration.inMilliseconds - player.position.inMilliseconds;
    final quiet = Theme.of(context).textTheme.labelMedium
        ?.copyWith(color: KColors.onArt.withValues(alpha: .8), height: 1.4);
    return PlayingStage(
      tv: d.isTv,
      activity: TvInputSignal.instance,
      cover: PlayingBookArt(service: service, named: !_chapters && !d.isTv),
      playing: player.playing || player.buffering,
      title: book.title,
      titleKey: const ValueKey('book-title'),
      subtitle: book.author,
      heading: l.audiobookLabel,
      closeLabel: l.audiobookClose,
      detail: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: d.isTv
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          Text(
            chapterTitle,
            key: const ValueKey('book-chapter-title'),
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontSize: d.isDesktop ? 17 : null),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
          Text(
            [
              l.audiobookPartOf(i + 1, chapters.length),
              if (left > 0) l.audiobookLeft(formatTimecode(left)),
            ].join('  ·  '),
            key: const ValueKey('book-left'),
            style: quiet,
            maxLines: 2,
            textAlign: TextAlign.center,
          ),
        ],
      ),
      line: PlayingLine(
        key: const ValueKey('book-slider'),
        label: chapterTitle,
        position: Duration(milliseconds: inChapter),
        duration: Duration(milliseconds: length),
        step: const Duration(seconds: 30),
        scale: d.isTv ? 1.3 : 1,
        onSeek: (at) => player.seek(Duration(milliseconds: start) + at),
      ),
      transport: (layout) => [
        transportButton(
          layout,
          PlayerGlyph.previous,
          key: const ValueKey('book-prev-chapter'),
          tooltip: l.audiobookPreviousChapter,
          onPressed: player.previousChapter,
        ),
        transportButton(
          layout,
          PlayerGlyph.back,
          key: const ValueKey('book-back30'),
          tooltip: l.audiobookBack30,
          label: '30',
          onPressed: player.back,
        ),
        FocusIconButton(
          key: const ValueKey('book-play'),
          glyph: player.playing ? PlayerGlyph.pause : PlayerGlyph.play,
          tooltip: player.playing ? l.audiobookPause : l.audiobookListen,
          size: 60 * layout.scale,
          iconSize: 32 * layout.scale,
          ring: true,
          // The ring is the whole book, the line its chapter.
          progress: player.duration <= Duration.zero
              ? 0
              : (player.position.inMilliseconds /
                        player.duration.inMilliseconds)
                    .clamp(0.0, 1.0),
          autofocus: d.isTv,
          onPressed: player.togglePlay,
        ),
        transportButton(
          layout,
          PlayerGlyph.forward,
          key: const ValueKey('book-forward30'),
          tooltip: l.audiobookForward30,
          label: '30',
          onPressed: player.forward,
        ),
        transportButton(
          layout,
          PlayerGlyph.next,
          key: const ValueKey('book-next-chapter'),
          tooltip: l.audiobookNextChapter,
          onPressed: i + 1 < chapters.length ? player.nextChapter : null,
        ),
      ],
      // The speed stands left of the transport where there is a left.
      modes: (layout) => layout == PlayerBarLayout.phone
          ? const []
          : [_speedButton(layout, l, player), _sleepButton(layout, l, player)],
      tools: (layout) => [
        if (layout == PlayerBarLayout.phone) ...[
          _speedButton(layout, l, player),
          _sleepButton(layout, l, player),
        ],
        sideButton(
          layout,
          key: const ValueKey('book-chapters'),
          icon: Icons.format_list_bulleted_rounded,
          tooltip: l.audiobookChapters,
          active: _chapters,
          focusNode: _opener,
          onPressed: () => _showChapters(!_chapters),
        ),
      ],
      lamp: (child) => PlayingRoom(
        url: book.artworkUri,
        seed: openBookSeed(service),
        child: child,
      ),
      landing: (cover, radius) => FilmLanding(radius: radius, child: cover),
      panel: !_chapters
          ? null
          : _ChapterList(
              player: player,
              coverUrl: book.artworkUri,
              coverSeed: openBookSeed(service),
              onPick: (i) {
                player.jumpToChapter(i);
                // In the hand the list has the place of the cover.
                if (d.isCompact(context)) setState(() => _chapters = false);
              },
            ),
    );
  }

  Widget _speedButton(
    PlayerBarLayout layout,
    AppLocalizations l,
    BookPlayerController player,
  ) => StageWord(
    key: const ValueKey('book-speed'),
    icon: Icons.speed_rounded,
    label: speedText(l, player.speed),
    active: player.speed != 1,
    scale: layout.scale,
    onPressed: () => _speed(context),
  );

  Widget _sleepButton(
    PlayerBarLayout layout,
    AppLocalizations l,
    BookPlayerController player,
  ) {
    final sleep = player.sleepTimer;
    return sleep == null
        ? sideButton(
            layout,
            key: const ValueKey('book-sleep'),
            icon: Icons.bedtime_outlined,
            tooltip: l.audiobookSleepTimer,
            onPressed: () => _sleep(context, player),
          )
        : StageWord(
            key: const ValueKey('book-sleep'),
            icon: Icons.bedtime_rounded,
            label: sleep.endOfChapter
                ? l.audiobookSleepEndOfChapter
                : l.audiobookSleepIn(
                    formatTimecode(player.sleepLeft?.inMilliseconds ?? 0),
                  ),
            active: true,
            scale: layout.scale,
            onPressed: () => _sleep(context, player),
          );
  }

  Future<void> _speed(BuildContext context) => showKSheet<void>(
    context: context,
    isScrollControlled: true,
    // On a TV the words are larger: the speeds still stand in one line.
    constraints: BoxConstraints(
      maxWidth: KDensity.of(context).isTv ? 820 : 660,
    ),
    builder: (_) => _SpeedSheet(service: Services.read(context).audiobooks),
  );

  Future<void> _sleep(BuildContext context, BookPlayerController player) async {
    final l = context.l10n;
    final current = player.sleepTimer;
    Widget option(String key, String label, SleepTimer? value) => KChoiceTile(
      key: ValueKey('book-sleep-$key'),
      title: Text(label),
      selected: value == current,
      autofocus: value == current,
      onTap: () {
        player.setSleepTimer(value);
        Navigator.of(context).pop();
      },
    );
    await showKSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (context) => SafeArea(
        child: ScrollFade(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _SheetTitle(l.audiobookSleepTimer),
                option('off', l.audiobookSleepOff, null),
                // The one most books are left with.
                option(
                  'end-of-chapter',
                  l.audiobookSleepEndOfChapter,
                  const SleepTimer.endOfChapter(),
                ),
                for (final m in sleepMinutes)
                  option(
                    '$m',
                    l.audiobookSleepMinutes(m),
                    SleepTimer.after(Duration(minutes: m)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The speed as a line (DSN-054): the voice changes while the thumb moves;
/// the speeds people use stand under it and close the sheet.
class _SpeedSheet extends StatefulWidget {
  const _SpeedSheet({required this.service});

  final AudiobookService service;

  @override
  State<_SpeedSheet> createState() => _SpeedSheetState();
}

class _SpeedSheetState extends State<_SpeedSheet> {
  static final _least = BookPlayerController.speeds.first;
  static final _most = BookPlayerController.speeds.last;

  /// Under the thumb.
  late double _value = widget.service.player.speed;

  /// Where the remote starts: the speed that is set, or the nearest to it.
  late final double _start = BookPlayerController.speeds.reduce(
    (a, b) => (a - _value).abs() <= (b - _value).abs() ? a : b,
  );

  void _set(double v) {
    // Steps of 0.05; floats of a slider are not exact.
    final to = (v * 20).round() / 20;
    if (to == _value) return;
    setState(() => _value = to);
    widget.service.setSpeed(to);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SheetTitle(l.audiobookSpeed),
            Text(
              speedText(l, _value),
              key: const ValueKey('book-speed-value'),
              style: theme.textTheme.displayLarge?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 6),
            KSlider(
              key: const ValueKey('book-speed-slider'),
              pill: true,
              value: _value.clamp(_least, _most),
              min: _least,
              max: _most,
              divisions: ((_most - _least) * 20).round(),
              semanticLabel: l.audiobookSpeed,
              semanticFormatterCallback: (v) => speedText(l, v),
              onChanged: _set,
            ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: d.isTv ? 14 : 8,
              runSpacing: 8,
              children: [
                for (final s in BookPlayerController.speeds)
                  FilterPill(
                    key: ValueKey('book-speed-${speedLabel(s)}'),
                    label: speedText(l, s),
                    selected: s == _value,
                    autofocus: d.isTv && s == _start,
                    onTap: () {
                      widget.service.setSpeed(s);
                      Navigator.of(context).pop();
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

/// The chapters beside the cover: what was heard, the one that plays and how
/// far it is.
class _ChapterList extends StatefulWidget {
  const _ChapterList({
    required this.player,
    required this.coverUrl,
    required this.coverSeed,
    required this.onPick,
  });

  final BookPlayerController player;
  final String? coverUrl;
  final String coverSeed;
  final ValueChanged<int> onPick;

  @override
  State<_ChapterList> createState() => _ChapterListState();
}

class _ChapterListState extends State<_ChapterList> {
  /// Round each row: one key that went from chapter to chapter built the row
  /// anew, and the remote was on the next one.
  final _rows = <int, FocusNode>{};

  FocusNode _row(int i) => _rows.putIfAbsent(
    i,
    () => FocusNode(
      debugLabel: 'book-chapter-$i',
      canRequestFocus: false,
      skipTraversal: true,
    ),
  );

  /// Near the chapter that plays; the rest is brought in after the layout.
  late final _scroll = ScrollController(
    initialScrollOffset: widget.player.chapterIndex < 4
        ? 0
        : (widget.player.chapterIndex - 2) * 52,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final row = _row(widget.player.chapterIndex);
      final c = row.context;
      if (c == null) return;
      Scrollable.ensureVisible(c, alignment: .3);
      if (KDensity.of(context).isTv) {
        row.traversalDescendants.firstOrNull?.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final n in _rows.values) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final player = widget.player;
    final chapters = player.chapters;
    final at = player.position.inMilliseconds;
    return FocusTraversalGroup(
      child: ScrollFade(
        child: ListView.builder(
          key: const ValueKey('book-chapter-list'),
          controller: _scroll,
          padding: const EdgeInsets.only(bottom: 32),
          itemCount: chapters.length + 1,
          itemBuilder: (context, n) {
            if (n == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                child: Semantics(
                  header: true,
                  child: Text(
                    l.audiobookChapters,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              );
            }
            final i = n - 1;
            final (start, end) = player.chapterBounds(i);
            final current = i == player.chapterIndex;
            return Focus(
              focusNode: _row(i),
              child: TrackRow(
                key: ValueKey('book-chapter-$i'),
                number: '${i + 1}',
                title: chapters[i].title ?? l.audiobookChapter(i + 1),
                titleLines: 2,
                quiet: KColors.onArt.withValues(alpha: .76),
                trailing: end > start ? formatTimecode(end - start) : '',
                current: current,
                playing: current && player.playing,
                progress: current && end > start
                    ? ((at - start) / (end - start)).clamp(0.0, 1.0)
                    : null,
                done: end > start && at >= end,
                artUrl: widget.coverUrl,
                artSeed: widget.coverSeed,
                onTap: () => widget.onPick(i),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The title of a choice sheet.
class _SheetTitle extends StatelessWidget {
  const _SheetTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    ),
  );
}
