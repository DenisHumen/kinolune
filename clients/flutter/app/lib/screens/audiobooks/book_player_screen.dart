// SPDX-License-Identifier: MPL-2.0
//
// MUS-018: the book player — cover, the chapter and where in it, ±30 s,
// previous and next chapter, the speed (0.5–3×), the sleep timer (minutes
// or «до конца главы») and the chapter list.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaFold;

import '../../integration/player.dart';
import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/artwork.dart';
import '../../widgets/focusable.dart';
import '../../widgets/format.dart';
import '../../widgets/k_overlays.dart';
import '../../widgets/k_slider.dart';

/// Opens the book player over everything.
void openBookPlayer(BuildContext context) {
  Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => const BookPlayerScreen(),
    ),
  );
}

/// `1.25` for 1.25, `2` for 2.0.
String speedLabel(double s) {
  final t = s.toStringAsFixed(2);
  return t.replaceFirst(RegExp(r'\.?0+$'), '');
}

/// The minutes the sleep timer offers.
const sleepMinutes = [5, 10, 15, 30, 45, 60];

class BookPlayerScreen extends StatefulWidget {
  const BookPlayerScreen({super.key});

  @override
  State<BookPlayerScreen> createState() => _BookPlayerScreenState();
}

class _BookPlayerScreenState extends State<BookPlayerScreen> {
  /// Where the slider is dragged to, in the chapter.
  double? _drag;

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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final player = services.audiobooks.player;
    final l = context.l10n;
    final d = KDensity.of(context);
    // DSN-030: like the music «Сейчас играет» — the cover blurred under
    // the page, the cover itself with the card radius, the round buttons
    // of the player (pa_player FocusIconButton) and glass sheets.
    final book = player.book;
    // UI-080: the cover above the fold (left of it), the buttons below it
    // (right).
    final fold = PaFold.of(context);
    final inset = MediaQuery.paddingOf(context);
    return Scaffold(
      key: const ValueKey('book-player'),
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        leading: Center(
          child: FocusIconButton(
            icon: Icons.keyboard_arrow_down_rounded,
            tooltip: l.audiobookClose,
            size: 44,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
        actions: [
          FocusIconButton(
            key: const ValueKey('book-chapters'),
            icon: Icons.format_list_bulleted_rounded,
            tooltip: l.audiobookChapters,
            size: 44,
            onPressed: () => _chapters(context, player),
          ),
          SizedBox(width: d.pageInsets.right / 2),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (book != null)
            ImageFiltered(
              key: const ValueKey('book-backdrop'),
              imageFilter: ImageFilter.blur(sigmaX: 60, sigmaY: 60),
              child: Opacity(
                opacity: .45,
                child: Artwork(
                  url: book.artworkUri,
                  seed: book.key ?? book.title,
                  style: ArtStyle.album,
                  title: book.title,
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  KColors.sunken.withValues(alpha: .35),
                  KColors.bgBase.withValues(alpha: .93),
                ],
              ),
            ),
          ),
          SafeArea(
            child: ListenableBuilder(
              listenable: player,
              builder: (context, _) {
                final book = player.book;
                if (book == null) return const SizedBox.shrink();
                return LayoutBuilder(
                  builder: (context, c) {
                    final wide = c.maxWidth > 760;
                    final cover = ClipRRect(
                      borderRadius: BorderRadius.circular(d.cardRadius),
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: Artwork(
                          url: book.artworkUri,
                          seed: book.key ?? book.title,
                          style: ArtStyle.album,
                          title: book.title,
                        ),
                      ),
                    );
                    final controls = _controls(context, player);
                    if (wide) {
                      // The left column, up to the fold.
                      final column = fold == null || fold.horizontal
                          ? null
                          : fold.bounds.left - inset.left - 32 - 16;
                      final split = column != null && column >= 200;
                      final art = ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: cover,
                      );
                      return Padding(
                        padding: const EdgeInsets.all(32),
                        child: Row(
                          children: [
                            if (split)
                              SizedBox(
                                width: column,
                                child: Center(child: art),
                              )
                            else
                              Flexible(child: art),
                            SizedBox(
                              width: split ? fold!.bounds.width + 32 : 48,
                            ),
                            // UI-061: a phone held sideways at 200 % scrolls.
                            Expanded(
                              child: Center(
                                child: SingleChildScrollView(child: controls),
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    var side = (c.maxHeight * .42).clamp(160.0, 360.0);
                    var gap = 24.0;
                    if (fold != null && fold.horizontal) {
                      // The room starts under the app bar.
                      final top =
                          fold.window.height - inset.bottom - c.maxHeight;
                      final above = fold.bounds.top - top - 8 - 16;
                      if (above >= 160) {
                        side = math.min(side, above);
                        gap = above - side + fold.bounds.height + 32;
                      }
                    }
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                      child: Column(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: side),
                            child: cover,
                          ),
                          SizedBox(height: gap),
                          controls,
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _controls(BuildContext context, BookPlayerController player) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final book = player.book!;
    final chapters = player.chapters;
    final i = player.chapterIndex;
    final (start, end) = player.chapterBounds(i);
    final length = (end - start).clamp(0, 1 << 40);
    final inChapter = (player.position.inMilliseconds - start).clamp(0, length);
    final shown = _drag?.round() ?? inChapter;
    final chapterTitle = chapters[i].title ?? l.audiobookChapter(i + 1);
    final left =
        player.duration.inMilliseconds - player.position.inMilliseconds;
    final sleep = player.sleepTimer;
    final sleepLeft = player.sleepLeft;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          book.title,
          key: const ValueKey('book-title'),
          style: theme.textTheme.headlineSmall,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
        if (book.author != null)
          Text(
            book.author!,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: KColors.textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
        const SizedBox(height: 16),
        Text(
          chapterTitle,
          key: const ValueKey('book-chapter-title'),
          style: theme.textTheme.titleMedium,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
        Text(
          l.audiobookPartOf(i + 1, chapters.length),
          style: theme.textTheme.labelSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        KSlider(
          key: const ValueKey('book-slider'),
          semanticLabel: chapterTitle,
          semanticFormatterCallback: (v) => formatTimecode(v.round()),
          value: shown.toDouble().clamp(0, length.toDouble()),
          max: length <= 0 ? 1 : length.toDouble(),
          onChanged: length <= 0 ? null : (v) => setState(() => _drag = v),
          onChangeEnd: length <= 0
              ? null
              : (v) {
                  setState(() => _drag = null);
                  player.seek(Duration(milliseconds: start + v.round()));
                },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Text(formatTimecode(shown), style: theme.textTheme.labelSmall),
              // UI-061: at 200 % the time left wraps between the timecodes.
              Expanded(
                child: left > 0
                    ? Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          l.audiobookLeft(formatTimecode(left)),
                          key: const ValueKey('book-left'),
                          style: theme.textTheme.labelSmall,
                          textAlign: TextAlign.center,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              Text(
                '-${formatTimecode(length - shown)}',
                style: theme.textTheme.labelSmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FocusIconButton(
                key: const ValueKey('book-prev-chapter'),
                tooltip: l.audiobookPreviousChapter,
                size: 52,
                icon: Icons.skip_previous_rounded,
                onPressed: player.previousChapter,
              ),
              const SizedBox(width: 8),
              FocusIconButton(
                key: const ValueKey('book-back30'),
                tooltip: l.audiobookBack30,
                size: 56,
                icon: Icons.replay_30_rounded,
                onPressed: player.back,
              ),
              const SizedBox(width: 12),
              FocusIconButton(
                key: const ValueKey('book-play'),
                tooltip: player.playing ? l.audiobookPause : l.audiobookListen,
                size: 76,
                filled: true,
                autofocus: true,
                icon: player.playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                onPressed: player.togglePlay,
              ),
              const SizedBox(width: 12),
              FocusIconButton(
                key: const ValueKey('book-forward30'),
                tooltip: l.audiobookForward30,
                size: 56,
                icon: Icons.forward_30_rounded,
                onPressed: player.forward,
              ),
              const SizedBox(width: 8),
              FocusIconButton(
                key: const ValueKey('book-next-chapter'),
                tooltip: l.audiobookNextChapter,
                size: 52,
                icon: Icons.skip_next_rounded,
                onPressed: i + 1 < chapters.length ? player.nextChapter : null,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            KButton(
              key: const ValueKey('book-speed'),
              icon: Icons.speed_rounded,
              label: l.audiobookSpeedValue(speedLabel(player.speed)),
              onPressed: () => _speed(context),
            ),
            KButton(
              key: const ValueKey('book-sleep'),
              icon: sleep == null
                  ? Icons.bedtime_outlined
                  : Icons.bedtime_rounded,
              label: sleep == null
                  ? l.audiobookSleepTimer
                  : sleep.endOfChapter
                  ? l.audiobookSleepEndOfChapter
                  : l.audiobookSleepIn(
                      formatTimecode(sleepLeft?.inMilliseconds ?? 0),
                    ),
              onPressed: () => _sleep(context, player),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _speed(BuildContext context) async {
    final service = Services.read(context).audiobooks;
    final l = context.l10n;
    await showKSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SheetTitle(l.audiobookSpeed),
              for (final s in BookPlayerController.speeds)
                KChoiceTile(
                  key: ValueKey('book-speed-${speedLabel(s)}'),
                  title: Text(l.audiobookSpeedValue(speedLabel(s))),
                  selected: s == service.player.speed,
                  autofocus: s == service.player.speed,
                  onTap: () {
                    service.setSpeed(s);
                    Navigator.of(context).pop();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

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
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SheetTitle(l.audiobookSleepTimer),
              option('off', l.audiobookSleepOff, null),
              for (final m in sleepMinutes)
                option(
                  '$m',
                  l.audiobookSleepMinutes(m),
                  SleepTimer.after(Duration(minutes: m)),
                ),
              option(
                'end-of-chapter',
                l.audiobookSleepEndOfChapter,
                const SleepTimer.endOfChapter(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _chapters(
    BuildContext context,
    BookPlayerController player,
  ) async {
    final l = context.l10n;
    final chapters = player.chapters;
    final current = player.chapterIndex;
    await showKSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .7,
          ),
          child: ListView.builder(
            key: const ValueKey('book-chapter-list'),
            shrinkWrap: true,
            itemCount: chapters.length + 1,
            itemBuilder: (context, n) {
              if (n == 0) return _SheetTitle(l.audiobookChapters);
              final i = n - 1;
              final (start, end) = player.chapterBounds(i);
              return KChoiceTile(
                key: ValueKey('book-chapter-$i'),
                selected: i == current,
                autofocus: i == current,
                leading: SizedBox(
                  width: 28,
                  child: Text(
                    '${i + 1}',
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: KColors.textSecondary),
                  ),
                ),
                title: Text(chapters[i].title ?? l.audiobookChapter(i + 1)),
                subtitle: end > start
                    ? Text(formatTimecode(end - start))
                    : null,
                onTap: () {
                  player.jumpToChapter(i);
                  Navigator.of(context).pop();
                },
              );
            },
          ),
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
