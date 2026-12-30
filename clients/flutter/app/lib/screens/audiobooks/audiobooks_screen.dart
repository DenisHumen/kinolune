// SPDX-License-Identifier: MPL-2.0
//
// MUS-018: the «Аудиокниги» section — its own place in the navigation,
// shown only while the library has books (the core finds them; the user
// never says what is a book). «Продолжить слушать» first, then every book;
// a book page with its chapters; the mini bar of the open book.
//
// DSN-054: the book listened to last stands large on top and lights the
// shelf; the chapters of a page show what was heard; the mini player is the
// one of music.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaCrescent;
import 'package:pa_player/pa_player.dart' show MiniPlayer, PlayingLine;

import '../../features/audiobooks/audiobook_service.dart';
import '../../integration/library.dart';
import '../../integration/player.dart';
import '../../l10n/l10n.dart';
import '../../profiles/grown_ups_only.dart';
import '../../services/app_services.dart';
import '../../shell/film_route.dart' show filmRoute;
import '../../theme/kinolune_theme.dart';
import '../sources_screen.dart';
import '../../widgets/anchored_grid.dart';
import '../../widgets/artwork.dart';
import '../../widgets/cards.dart';
import '../../widgets/focusable.dart';
import '../../widgets/format.dart';
import '../music/music_widgets.dart';
import 'book_player_screen.dart';

/// Author, else nothing.
String bookByline(Audiobook b) => b.author ?? '';

/// What the card says under the title: progress, else the author.
String bookCardSubtitle(AppLocalizations l, Audiobook b) {
  final p = b.progress;
  if (p != null && p.finished) return l.audiobookFinished;
  if (b.inProgress && b.durationMs > 0) {
    return l.audiobookLeft(_left(l, b.durationMs - p!.positionMs));
  }
  return [
    bookByline(b),
    if (b.durationMs > 0) formatRuntime(l, b.durationMs),
  ].where((s) => s.isNotEmpty).join(' · ');
}

/// «1 ч 20 мин»; the last minute by the second.
String _left(AppLocalizations l, int ms) {
  final long = formatRuntime(l, ms);
  return long.isEmpty ? formatTimecode(ms) : long;
}

/// The cover of a book.
Widget bookArt(Audiobook b) =>
    Artwork(url: b.coverUri, seed: b.id, style: ArtStyle.album, title: b.title);

/// Audiobooks: books in progress first (MUS-018), «Все» opens the section.
class BooksRow extends StatelessWidget {
  const BooksRow({
    super.key,
    required this.books,
    required this.onSeeAll,
    this.rowKey = const ValueKey('home-row-audiobooks'),
  });

  final Key rowKey;

  /// Cards of the row; the last one opens all of them.
  static const limit = 20;

  final List<Audiobook> books;
  final VoidCallback onSeeAll;

  @override
  Widget build(BuildContext context) {
    if (books.isEmpty) return const SizedBox.shrink();
    final d = KDensity.of(context);
    final started = [
      for (final b in books)
        if (b.inProgress) b,
    ]..sort((a, b) => b.progress!.updatedAt.compareTo(a.progress!.updatedAt));
    final list = [
      ...started,
      for (final b in books)
        if (!b.inProgress) b,
    ].take(limit).toList();
    return Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: MediaRow(
        key: rowKey,
        title: context.l10n.navAudiobooks,
        itemCount: list.length,
        height: albumRowHeight(d, MediaQuery.textScalerOf(context)),
        onSeeAll: onSeeAll,
        seeAllTileWidth: d.albumWidth,
        seeAllAspect: 1,
        total: books.length,
        itemBuilder: (context, i) => BookCard(
          book: list[i],
          width: d.albumWidth,
          onTap: () => openAudiobook(context, list[i]),
        ),
      ),
    );
  }
}

class AudiobooksScreen extends StatelessWidget {
  const AudiobooksScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final service = Services.of(context).audiobooks;
    final d = KDensity.of(context);
    final l = context.l10n;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final books = service.books;
        final started =
            [
              for (final b in books)
                if (b.inProgress) b,
            ]..sort(
              (a, b) => b.progress!.updatedAt.compareTo(a.progress!.updatedAt),
            );
        return CustomScrollView(
          key: const ValueKey('audiobooks-screen'),
          clipBehavior: Clip.none,
          slivers: [
            SliverToBoxAdapter(child: PageTitle(l.audiobookTitle)),
            if (books.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: Icons.menu_book_outlined,
                  picture: const PaCrescent(size: 132),
                  title: l.audiobookEmptyTitle,
                  message: l.audiobookEmptyMessage,
                  // DSN-028 №4: the one button that fixes it.
                  action: GrownUpsOnly(
                    child: KButton(
                      key: const ValueKey('audiobooks-empty-sources'),
                      primary: true,
                      lens: true,
                      autofocus: d.isTv,
                      icon: Icons.folder_open_rounded,
                      label: l.sourcesManage,
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SourcesScreen(),
                        ),
                      ),
                    ),
                  ),
                ),
              )
            else ...[
              if (started.firstOrNull case final book?)
                SliverToBoxAdapter(child: _hero(context, service, book)),
              if (started.length > 1)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(bottom: d.rowGap),
                    child: MediaRow(
                      key: const ValueKey('audiobooks-continue'),
                      title: l.audiobookContinue,
                      itemCount: started.length - 1,
                      height: albumRowHeight(
                        d,
                        MediaQuery.textScalerOf(context),
                      ),
                      itemBuilder: (context, i) => BookCard(
                        book: started[i + 1],
                        width: d.albumWidth,
                        onTap: () => openAudiobook(context, started[i + 1]),
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: musicPagePadding(d),
                sliver: SliverToBoxAdapter(
                  child: MusicSectionTitle(l.audiobookAll),
                ),
              ),
              SliverPadding(
                padding: musicPagePadding(d),
                sliver: AnchoredSliverGrid(
                  key: const ValueKey('audiobooks-grid'),
                  gridDelegate: CardGridDelegate(
                    foldGutter: d.foldGutter,
                    minItemWidth: d.albumWidth,
                    mainSpacing: 18,
                    crossSpacing: d.gap,
                    artAspect: 1,
                    extraHeight: cardCaptionHeight(
                      d,
                      MediaQuery.textScalerOf(context),
                    ),
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => LayoutBuilder(
                      builder: (context, c) => BookCard(
                        key: ValueKey('audiobook-card-$i'),
                        book: books[i],
                        width: c.maxWidth,
                        onTap: () => openAudiobook(context, books[i]),
                      ),
                    ),
                    childCount: books.length,
                  ),
                ),
              ),
            ],
            SliverToBoxAdapter(
              child: SizedBox(height: d.bottomOf(context) + 90),
            ),
          ],
        );
      },
    );
  }
}

/// «Продолжить слушать», large: the chapter and what is left, the ring of
/// the button shows what was heard.
Widget _hero(BuildContext context, AudiobookService service, Audiobook book) {
  final d = KDensity.of(context);
  final l = context.l10n;
  final p = book.progress!;
  final i = book.chapters.lastIndexWhere((c) => c.bookStartMs <= p.positionMs);
  return CoverHero(
    key: const ValueKey('audiobooks-hero'),
    url: book.coverUri,
    seed: book.id,
    overline: l.musicLastPlayed,
    title: book.title,
    subtitle: bookByline(book),
    detail: i < 0 ? null : book.chapters[i].title ?? l.audiobookChapter(i + 1),
    onOpen: () => openAudiobook(context, book),
    primary: KButton(
      key: const ValueKey('audiobooks-hero-listen'),
      label: l.audiobookContinue,
      detail: bookCardSubtitle(l, book),
      icon: Icons.play_arrow_rounded,
      primary: true,
      lens: true,
      progress: p.fraction,
      expand: CoverHero.stacked(context),
      autofocus: d.isTv,
      onPressed: () async {
        await service.play(book);
        if (context.mounted) openBookPlayer(context);
      },
    ),
  );
}

/// A square book card with a progress line on the cover.
class BookCard extends StatelessWidget {
  const BookCard({
    super.key,
    required this.book,
    required this.width,
    this.onTap,
  });

  final Audiobook book;
  final double width;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final fraction = book.inProgress ? book.progress!.fraction : null;
    return Stack(
      children: [
        AlbumCard(
          width: width,
          seed: book.id,
          artUrl: book.coverUri,
          title: book.title,
          subtitle: bookCardSubtitle(l, book),
          onTap: onTap,
        ),
        if (fraction != null)
          Positioned(
            left: 8,
            right: 8,
            top: width - 12,
            child: IgnorePointer(child: KProgressBar(value: fraction)),
          ),
      ],
    );
  }
}

/// Opens the page of [book].
void openAudiobook(BuildContext context, Audiobook book) =>
    Navigator.of(context).push(
      filmRoute(
        context,
        coverOrigin(book.id),
        (_) => AudiobookScreen(bookId: book.id, initial: book),
      ),
    );

/// The page of a book: what it is, «Слушать» / «Продолжить с …» and the
/// chapters.
class AudiobookScreen extends StatelessWidget {
  const AudiobookScreen({
    super.key,
    required this.bookId,
    required this.initial,
  });

  final String bookId;

  /// The book as it was when opened (the list may change meanwhile).
  final Audiobook initial;

  @override
  Widget build(BuildContext context) {
    final service = Services.of(context).audiobooks;
    return ListenableBuilder(
      listenable: Listenable.merge([service, service.player]),
      builder: (context, _) {
        final book =
            service.books.where((b) => b.id == bookId).firstOrNull ?? initial;
        return _page(context, service, book);
      },
    );
  }

  Widget _page(BuildContext context, AudiobookService service, Audiobook book) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context);
    final open =
        service.player.book != null && service.player.book!.key == book.key;
    final current = open ? service.player.chapterIndex : -1;
    final p = book.progress;
    final label = p == null || p.positionMs <= 0
        ? l.audiobookListen
        : p.finished
        ? l.audiobookListenAgain
        : l.audiobookContinueFrom(formatTimecode(p.positionMs));
    final series = book.series;
    return MusicPage(
      slivers: [
        SliverToBoxAdapter(
          child: CoverPageHeader(
            art: bookArt(book),
            artUrl: book.coverUri,
            artSeed: book.id,
            overline: l.audiobookLabel,
            title: book.title,
            link: bookByline(book).isEmpty
                ? null
                : HeaderLink(label: bookByline(book), onTap: null),
            facts: [
              if (book.year != null) '${book.year}',
              if (book.chapters.isNotEmpty)
                l.audiobookChapterCount(book.chapters.length),
              formatRuntime(l, book.durationMs),
            ].where((s) => s.isNotEmpty).join('  ·  '),
            details: [
              if (book.narrator != null) l.audiobookNarrator(book.narrator!),
              if (series != null)
                book.seriesNumberLabel == null
                    ? series
                    : l.audiobookSeriesNumber(series, book.seriesNumberLabel!),
            ].join('  ·  '),
            primary: KButton(
              key: const ValueKey('audiobook-listen'),
              label: label,
              detail: book.inProgress ? bookCardSubtitle(l, book) : null,
              icon: Icons.play_arrow_rounded,
              primary: true,
              lens: true,
              progress: book.inProgress ? p!.fraction : null,
              expand: CoverHero.stacked(context),
              autofocus: !d.isPhone,
              onPressed: () async {
                await service.play(
                  book,
                  startMs: p != null && p.finished ? 0 : null,
                );
                if (context.mounted) openBookPlayer(context);
              },
            ),
          ),
        ),
        // MUS-019: the description of the matched Open Library work; a
        // book not recognized for sure says so instead.
        if (book.description != null || book.needsReview)
          SliverPadding(
            padding: musicPagePadding(d, bottom: 24),
            sliver: SliverToBoxAdapter(
              child: book.description != null
                  ? BookDescription(
                      key: ValueKey('audiobook-about:${book.id}'),
                      text: book.description!,
                    )
                  : Text(
                      l.audiobookNeedsReview,
                      key: const ValueKey('audiobook-needs-review'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: KColors.textSecondary,
                      ),
                    ),
            ),
          ),
        SliverPadding(
          padding: musicPagePadding(d),
          sliver: SliverToBoxAdapter(
            child: MusicSectionTitle(l.audiobookChapters),
          ),
        ),
        SliverPadding(
          padding: musicPagePadding(d),
          sliver: SliverList.builder(
            itemCount: book.chapters.length,
            itemBuilder: (context, i) {
              final c = book.chapters[i];
              final end = c.bookStartMs + c.durationMs;
              final heard = p?.positionMs ?? 0;
              final here =
                  book.inProgress && heard >= c.bookStartMs && heard < end;
              return TrackRow(
                key: ValueKey('audiobook-chapter-$i'),
                number: '${i + 1}',
                title: c.title ?? l.audiobookChapter(i + 1),
                titleLines: 2,
                trailing: c.durationMs > 0 ? formatTimecode(c.durationMs) : '',
                current: i == current,
                playing: i == current && service.player.playing,
                // Where the listener is, open or not.
                progress: here && c.durationMs > 0
                    ? (heard - c.bookStartMs) / c.durationMs
                    : null,
                done: (p?.finished ?? false) || heard >= end,
                artUrl: book.coverUri,
                artSeed: book.id,
                onTap: () => service.playChapter(book, i),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// The mini player of the open book: the one of music (DSN-054).
class BookMiniBar extends StatelessWidget {
  const BookMiniBar({super.key, required this.style, this.surface});

  final MiniPlayerStyle style;
  final MiniPlayerSurface? surface;

  @override
  Widget build(BuildContext context) {
    final service = Services.of(context).audiobooks;
    final player = service.player;
    final l = context.l10n;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final b = player.book;
        if (b == null) return const SizedBox.shrink();
        final d = player.duration.inMilliseconds;
        final chapters = player.chapters;
        final i = player.chapterIndex;
        final desktop = style == MiniPlayerStyle.bar;
        // BUG-146: a node of its own for screen readers. Without it the
        // title, the chapter and the progress joined the node of the whole
        // window, and Windows lost the tree of the book player above.
        return Semantics(
          container: true,
          explicitChildNodes: true,
          child: MiniPlayer(
            style: style,
            surface: surface,
            barKey: const ValueKey('book-mini-bar'),
            cover: PlayingBookArt(service: service),
            coverUri: b.artworkUri,
            coverColour: generatedArtColour(openBookSeed(service)),
            title: b.title,
            subtitle: chapters.isEmpty
                ? b.author
                : chapters[i].title ?? l.audiobookChapter(i + 1),
            progress: d <= 0
                ? 0
                : (player.position.inMilliseconds / d).clamp(0.0, 1.0),
            playing: player.playing,
            openLabel: b.title,
            onOpen: (cover, body) =>
                openBookPlayer(context, cover: cover, body: body),
            onPlay: player.togglePlay,
            onNext: player.forward,
            before: [
              FocusIconButton(
                key: const ValueKey('book-bar-back30'),
                glyph: PlayerGlyph.back,
                glyphLabel: '30',
                tooltip: l.audiobookBack30,
                size: 40,
                iconSize: 26,
                onPressed: player.back,
              ),
            ],
            play: FocusIconButton(
              key: const ValueKey('book-bar-play'),
              glyph: player.playing ? PlayerGlyph.pause : PlayerGlyph.play,
              tooltip: player.playing ? l.audiobookPause : l.audiobookListen,
              size: 44,
              iconSize: 25,
              onPressed: player.togglePlay,
            ),
            after: [
              if (desktop)
                FocusIconButton(
                  key: const ValueKey('book-bar-forward30'),
                  glyph: PlayerGlyph.forward,
                  glyphLabel: '30',
                  tooltip: l.audiobookForward30,
                  size: 40,
                  iconSize: 26,
                  onPressed: player.forward,
                ),
            ],
            line: PlayingLine(
              position: player.position,
              duration: player.duration,
              step: const Duration(seconds: 30),
              onSeek: player.seek,
              label: b.title,
              scale: .86,
            ),
          ),
        );
      },
    );
  }
}

/// MUS-019: «О книге» — the Open Library description, folded to a few lines
/// with «Показать полностью», and where it comes from.
class BookDescription extends StatefulWidget {
  const BookDescription({super.key, required this.text});

  final String text;

  @override
  State<BookDescription> createState() => _BookDescriptionState();
}

class _BookDescriptionState extends State<BookDescription> {
  static const _folded = 5;
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium;
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: _folded,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: box.maxWidth);
        final long = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MusicSectionTitle(l.audiobookAbout),
            Text(
              widget.text,
              key: const ValueKey('audiobook-description'),
              maxLines: _open ? null : _folded,
              overflow: _open ? TextOverflow.visible : TextOverflow.ellipsis,
              style: style,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                if (long) ...[
                  KButton(
                    key: const ValueKey('audiobook-description-more'),
                    label: _open ? l.audiobookShowLess : l.audiobookShowMore,
                    onPressed: () => setState(() => _open = !_open),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(
                    l.audiobookDescriptionSource,
                    textAlign: long ? TextAlign.end : TextAlign.start,
                    style: theme.textTheme.labelSmall,
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
