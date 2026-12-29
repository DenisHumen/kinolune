// SPDX-License-Identifier: MPL-2.0
//
// The first screen of Home on a TV (DSN-065, docs/design/tv-mode.md 10.1):
// the picture of the film in focus from edge to edge, under it one low row.
// The first card is wide, what was watched last; the others are posters. No
// words lie on the picture: the name and one line of facts stand under the
// card in focus.
//
// «OK» on a card with the ring plays at once. «Up» from it is the capsule
// «Details» over the card; it is there only while the focus is on it.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAnimatedSwap, PaMotion;

import '../../integration/library.dart';
import '../../l10n/l10n.dart';
import '../../sync/live_progress.dart';
import '../../theme/kinolune_theme.dart' show KColors, KDensity, KMotion;
import '../../widgets/art_room.dart';
import '../../widgets/artwork.dart';
import '../../widgets/focusable.dart';
import '../../widgets/hero_art.dart';
import '../../widgets/tv_focus.dart' show TvFocus;
import '../parts/tv_aside.dart';
import '../parts/tv_parts.dart';
import '../title/tv_raise.dart';

/// A card of the row.
@immutable
class TvFirstCard {
  const TvFirstCard({
    required this.id,
    required this.title,
    required this.facts,
    required this.seed,
    required this.onPlay,
    this.wideUrl,
    this.posterUrl,
    this.art,
    this.about,
    this.progress,
    this.ring = true,
    this.onDetails,
    this.onMenu,
    this.words,
  });

  /// Not a film but a way to more of them: a matte card with these words.
  final String? words;

  final String id;
  final String title;

  /// The one line under the name; the time left moves with the device that
  /// plays it now.
  final String Function(Progress? now) facts;
  final String seed;
  final String? wideUrl;
  final String? posterUrl;

  /// The beginning of the story: it comes up on the wide card when the focus
  /// has stood on it.
  final String? about;

  /// Drawn instead of a picture there is none of.
  final Widget? art;
  final Progress? progress;

  /// «OK» plays; without it «OK» opens the page.
  final bool ring;
  final VoidCallback onPlay;

  /// The page of the title; null: it has none.
  final VoidCallback? onDetails;
  final ValueChanged<Offset>? onMenu;
}

/// Where everything stands on a canvas of [size], points. A larger interface
/// makes the canvas smaller: the words keep their size, the row gives way
/// and leaves the picture its window.
@immutable
class TvFirstPlan {
  const TvFirstPlan(this.size, {this.allWide = false});

  final Size size;

  /// Streams: every card is wide, its name under it.
  final bool allWide;

  /// The name of the next shelf and the edge of its cards.
  static final next = tvPx(96);
  static final gap = tvPx(40);

  /// From the lower edge of the row to that of the screen.
  static final _below = tvPx(262);

  double get height => size.height - next;
  double get rowHeight =>
      math.min(tvPx(306), tvPx(306) - (tvPx(1080) - size.height) * .34);
  double get rowTop => size.height - _below - rowHeight;
  double get wide => rowHeight * 540 / 306;
  double get poster => rowHeight * 204 / 306;
  double get captionTop => rowTop + rowHeight + tvPx(26);
  double get detailsTop => rowTop - tvPx(94);

  /// The left edge of card [i] in the row, without the margin of the page.
  double left(int i) => allWide
      ? i * (wide + gap)
      : i == 0
      ? 0
      : wide + gap + (i - 1) * (poster + gap);
  double width(int i) => allWide || i == 0 ? wide : poster;

  /// How far the row has to be scrolled for card [i]: it stands while the
  /// card and one neighbour are whole, then it goes under the focus.
  double scroll(int i, int count, double now, double margin) {
    final view = size.width - 2 * margin;
    final after = math.min(i + 1, count - 1), before = math.max(i - 1, 0);
    final most = left(before);
    final least = left(after) + width(after) - view;
    return math.max(0, least > most ? least : now.clamp(least, most));
  }
}

class TvFirstRow extends StatefulWidget {
  const TvFirstRow({
    super.key,
    required this.cards,
    required this.label,
    this.allWide = false,
  });

  final List<TvFirstCard> cards;

  /// What the row is, for a screen reader: nothing is written over it.
  final String label;

  /// Streams: a frame says nothing of whose it is, so every card is wide and
  /// has its name under it.
  final bool allWide;

  @override
  State<TvFirstRow> createState() => _TvFirstRowState();
}

class _TvFirstRowState extends State<TvFirstRow>
    with AutomaticKeepAliveClientMixin {
  /// Far down the page the list would forget which card it was.
  @override
  bool get wantKeepAlive => true;

  final _scroll = ScrollController();
  final _swap = Debouncer(const Duration(milliseconds: 200));

  /// Of the cards by their ids: a film that was watched moves to the front of
  /// the row, and the focus with it.
  final _nodes = <String, FocusNode>{};

  /// The focus was in the row when a page came over it.
  bool _owed = false;

  /// The card the words are about, by its id: the row may change under it.
  late String _at = widget.cards.first.id;

  /// The card the picture is of; it follows when the focus has stood.
  late String _picture = _at;
  bool _inRow = false, _onDetails = false;

  /// The card the remote stood on last.
  FocusNode? _last;

  FocusNode _nodeOf(String id) =>
      _nodes[id] ??= FocusNode(debugLabel: 'tv-first-$id');

  int _index(String id) {
    final i = widget.cards.indexWhere((c) => c.id == id);
    return i < 0 ? 0 : i;
  }

  @override
  void initState() {
    super.initState();
    // From the menu the remote comes to the first card, not to the one under
    // the word it left.
    _afterFrame(() => TvFocus.beginRowAt(_nodeOf(widget.cards.first.id)));
  }

  void _afterFrame(void Function() run) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) run();
      });

  @override
  void didUpdateWidget(TvFirstRow old) {
    super.didUpdateWidget(old);
    final here = {for (final c in widget.cards) c.id};
    final place = old.cards.indexWhere((c) => c.id == _at);
    if (!here.contains(_at)) {
      // Finished, hidden or off the air: its neighbour on the right.
      final next = math.min(math.max(place, 0), widget.cards.length - 1);
      final owed = _inRow || _under;
      _at = _picture = widget.cards[next].id;
      if (owed) _afterFrame(_giveFocus);
    } else if (place != _index(_at)) {
      // Moved, with the focus or without it.
      _afterFrame(() => _reveal(_index(_at)));
    }
    _afterFrame(() {
      _nodes.removeWhere((id, node) {
        if (widget.cards.any((c) => c.id == id)) return false;
        node.dispose();
        return true;
      });
    });
  }

  /// The page is under another one and has the focus in this row.
  bool get _under =>
      !(ModalRoute.isCurrentOf(context) ?? true) &&
      identical(FocusScope.of(context).focusedChild, _last);

  void _giveFocus() {
    if (!(ModalRoute.isCurrentOf(context) ?? true)) {
      _owed = true;
      return;
    }
    _owed = false;
    _nodeOf(_at).requestFocus();
    _reveal(_index(_at));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Back from the player.
    if ((ModalRoute.isCurrentOf(context) ?? true) && _owed) {
      _afterFrame(_giveFocus);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _swap.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  void _focused(TvFirstCard card, bool on) {
    if (!on) {
      setState(() => _inRow = false);
      return;
    }
    setState(() {
      _inRow = true;
      _at = card.id;
      _last = FocusManager.instance.primaryFocus;
    });
    _swap(() {
      if (mounted && card.words == null) setState(() => _picture = _at);
    });
    _toTop();
    _reveal(_index(card.id));
  }

  TvFirstPlan get _plan =>
      TvFirstPlan(MediaQuery.sizeOf(context), allWide: widget.allWide);

  /// The row goes only as far as card [i] needs.
  void _reveal(int i) {
    if (!_scroll.hasClients) return;
    final to = _plan
        .scroll(
          i,
          widget.cards.length,
          _scroll.offset,
          KDensity.of(context).pageInsets.left,
        )
        .clamp(0.0, _scroll.position.maxScrollExtent);
    if ((to - _scroll.offset).abs() < .5) return;
    if (PaMotion.of(context).reduceMotion) {
      _scroll.jumpTo(to);
    } else {
      _scroll
          .animateTo(to, duration: KMotion.page, curve: Curves.easeOutCubic)
          .ignore();
    }
  }

  /// The page turns back to its first screen as a whole.
  void _toTop() {
    final page = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (page == null || page.pixels == page.minScrollExtent) return;
    if (PaMotion.of(context).reduceMotion) {
      page.jumpTo(page.minScrollExtent);
    } else {
      page
          .animateTo(
            page.minScrollExtent,
            duration: KMotion.page,
            curve: Curves.easeOutCubic,
          )
          .ignore();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cards = widget.cards;
    final size = MediaQuery.sizeOf(context);
    final plan = _plan;
    final margin = KDensity.of(context).pageInsets.left;
    final at = _index(_at);
    final card = cards[at];
    // The way to all of them has no picture: the last film's stays.
    final shown = cards[_index(_picture)];
    final picture = shown.words == null ? shown : cards.first;
    return PlacedByPage(
      child: SizedBox(
        height: plan.height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              height: size.height,
              // The film lights the page below it.
              child: ArtRoomSource(
                backdropUrl: picture.wideUrl,
                posterUrl: picture.posterUrl,
                seed: picture.seed,
                child: _Picture(card: picture, plan: plan),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              // Room for the rim and for a card that has grown.
              top: plan.rowTop - _air,
              height: plan.rowHeight + 2 * _air,
              child: Semantics(
                container: true,
                explicitChildNodes: true,
                label: widget.label,
                child: SingleChildScrollView(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  padding: EdgeInsets.symmetric(
                    horizontal: margin,
                    vertical: _air,
                  ),
                  child: Row(
                    children: [
                      for (final (i, c) in cards.indexed) ...[
                        if (i > 0) SizedBox(width: TvFirstPlan.gap),
                        SizedBox(
                          key: ValueKey('tv-first-${c.id}'),
                          width: plan.width(i),
                          height: plan.rowHeight,
                          child: TvFilmCard(
                            card: c,
                            wide: widget.allWide || i == 0,
                            node: _nodeOf(c.id),
                            name: widget.allWide,
                            onFocus: (f) => _focused(c, f),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            // Under the card in focus, and with it while the row moves.
            AnimatedBuilder(
              animation: _scroll,
              builder: (context, child) {
                final from = _scroll.hasClients ? _scroll.offset : 0.0;
                final x = margin + plan.left(at) - from;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      top: plan.captionTop,
                      child: CustomSingleChildLayout(
                        delegate: _Under(x: x, margin: margin),
                        child: child,
                      ),
                    ),
                    if (card.onDetails case final open?)
                      Positioned(
                        left: x,
                        top: plan.detailsTop,
                        child: TvAside(
                          last: () => _last,
                          child: _Details(
                            reachable: _inRow || _onDetails,
                            onFocus: (f) {
                              setState(() => _onDetails = f);
                              if (f) _toTop();
                            },
                            onTap: open,
                          ),
                        ),
                      ),
                  ],
                );
              },
              child: _Leaves(
                child: _Caption(
                  card: card,
                  named: !widget.allWide,
                  more: card.ring && card.onDetails != null && !_onDetails,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static final _air = tvPx(24);
}

/// The picture of the film, whole and without words; its lower third goes
/// into the dark of the room, where the row stands.
class _Picture extends StatelessWidget {
  const _Picture({required this.card, required this.plan});

  final TvFirstCard card;
  final TvFirstPlan plan;

  @override
  Widget build(BuildContext context) {
    final h = plan.size.height;
    final dark = (plan.captionTop / h).clamp(0.0, 1.0);
    final from = ((plan.rowTop - tvPx(92)) / h).clamp(0.0, dark);
    return ExcludeSemantics(
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              KColors.bgBase.withValues(alpha: 0),
              KColors.bgBase.withValues(alpha: .62),
              KColors.bgBase.withValues(alpha: .97),
              KColors.bgBase,
            ],
            stops: [from, from + (dark - from) * .5, dark, 1],
          ),
        ),
        child: PaAnimatedSwap(
          fit: StackFit.expand,
          child: TvRaised(
            key: ValueKey('tv-first-picture-${card.id}'),
            id: card.seed,
            child: HeroArt(
              backdropUrl: card.wideUrl,
              posterUrl: card.posterUrl,
              seed: card.seed,
            ),
          ),
        ),
      ),
    );
  }
}

/// A poster, or the wide card, with its rim, ring and share.
class TvFilmCard extends StatelessWidget {
  const TvFilmCard({
    super.key,
    required this.card,
    required this.wide,
    required this.onFocus,
    required this.node,
    this.name = false,
    this.autofocus = false,
  });

  final bool autofocus;

  /// Its name stands under it.
  final bool name;

  final TvFirstCard card;
  final bool wide;
  final FocusNode node;
  final ValueChanged<bool> onFocus;

  static final _radius = tvPx(16);

  @override
  Widget build(BuildContext context) {
    final saved = card.progress;
    final picture = saved == null
        ? _build(context, null)
        : LiveProgress(
            itemId: saved.itemId,
            builder: (context, live) => _build(context, live ?? saved),
          );
    if (!name) return picture;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: picture),
        Positioned(
          left: 0,
          right: 0,
          bottom: -tvPx(26 + 46),
          child: ExcludeSemantics(
            child: Text(
              card.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _Name.style(38, 46),
            ),
          ),
        ),
      ],
    );
  }

  /// White in the focus, like everything one can press.
  static Widget _more(String words, bool focused) => TvMatte(
    focused: focused,
    radius: _radius,
    padding: EdgeInsets.all(tvPx(20)),
    child: Center(
      child: Text(
        // The number stands under the words.
        words.replaceFirst(' · ', '\n'),
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: tvPx(29),
          height: 1.24,
          fontWeight: FontWeight.w600,
          color: TvMatte.ink(focused: focused),
        ),
      ),
    ),
  );

  Widget _build(BuildContext context, Progress? now) => KFocusable(
    focusNode: node,
    autofocus: autofocus,
    onActivate: card.ring ? card.onPlay : card.onDetails ?? card.onPlay,
    onContextMenu: card.onMenu,
    onFocusChange: onFocus,
    radius: _radius,
    focusScale: wide ? 1.04 : 1.07,
    light: false,
    shadow: false,
    frame: false,
    clip: false,
    semanticLabel: card.words ?? '${card.title}, ${card.facts(now)}',
    builder: (context, focused) => card.words != null
        ? _more(card.words!, focused)
        : TvRim(
            focused: focused,
            radius: _radius,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(_radius),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  card.art ??
                      Artwork(
                        url: wide
                            ? card.wideUrl ?? card.posterUrl
                            : card.posterUrl,
                        seed: card.seed,
                        style: wide ? ArtStyle.backdrop : ArtStyle.poster,
                        // The name stands under the wide one, and the ring on it.
                        // In the focus it is under the poster too.
                        title: wide || (card.ring && focused)
                            ? null
                            : card.title,
                      ),
                  if (wide)
                    if (card.about case final words? when words.isNotEmpty)
                      _About(words: words, shown: focused, ring: card.ring),
                  if (card.ring && focused)
                    Positioned(
                      left: tvPx(20),
                      bottom: tvPx(20),
                      child: _Ring(share: now?.fraction),
                    )
                  else if (now != null)
                    Align(
                      alignment: Alignment.bottomLeft,
                      child: _Bar(share: now.fraction),
                    ),
                ],
              ),
            ),
          ),
  );
}

/// The beginning of the story on the lower part of the card, 1.2 s after the
/// focus came to stay. The top stays a picture; only the ground under the
/// letters gets dark. Not before the person has pressed anything: what they
/// see first is the picture.
class _About extends StatefulWidget {
  const _About({required this.words, required this.shown, required this.ring});

  final String words;
  final bool shown;

  /// The ring stands in the corner: the words go right of it.
  final bool ring;

  static const after = Duration(milliseconds: 1200);

  @override
  State<_About> createState() => _AboutState();
}

class _AboutState extends State<_About> {
  Timer? _dwell;
  bool _up = false;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(_About old) {
    super.didUpdateWidget(old);
    if (old.shown != widget.shown) _follow();
  }

  void _follow() {
    _dwell?.cancel();
    if (!widget.shown) {
      _up = false;
      return;
    }
    _dwell = Timer(_About.after, () {
      if (mounted) setState(() => _up = true);
    });
  }

  @override
  void dispose() {
    _dwell?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AnimatedOpacity(
      key: const ValueKey('tv-first-about'),
      opacity: _up ? 1 : 0,
      duration: PaMotion.of(context)
          .duration(Duration(milliseconds: _up ? 150 : 120)),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              TvColours.room.withValues(alpha: 0),
              TvColours.room.withValues(alpha: .78),
              TvColours.room.withValues(alpha: .78),
            ],
            stops: [.35, .59, 1],
          ),
        ),
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              tvPx(widget.ring ? 104 : 20),
              tvPx(20),
              tvPx(20),
              tvPx(20),
            ),
            child: Text(
              widget.words,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: tvPx(25),
                height: 32 / 25,
                color: TvColours.text,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// «OK» plays at once: a dark lens, a triangle, the light of what was
/// watched.
class _Ring extends StatelessWidget {
  const _Ring({required this.share});

  final double? share;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: tvPx(64),
    child: DecoratedBox(
      decoration: BoxDecoration(shape: BoxShape.circle, color: KColors.lens),
      child: TvRing(
        progress: share,
        focused: true,
        child: Center(
          child: Icon(
            Icons.play_arrow_rounded,
            size: tvPx(36),
            color: TvColours.text,
          ),
        ),
      ),
    ),
  );
}

class _Bar extends StatelessWidget {
  const _Bar({required this.share});

  final double share;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: tvPx(6),
    width: double.infinity,
    child: ColoredBox(
      color: TvColours.room.withValues(alpha: .55),
      child: FractionallySizedBox(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: share.clamp(0.0, 1.0),
        child: ColoredBox(color: TvColours.text),
      ),
    ),
  );
}

/// Goes out while the page turns to the next shelf: the last line would stand
/// cut at the top of the screen.
class _Leaves extends StatelessWidget {
  const _Leaves({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final page = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (page == null) return child;
    return AnimatedBuilder(
      animation: page,
      builder: (context, child) => Opacity(
        opacity: page.hasPixels
            ? (1 - page.pixels / tvPx(600)).clamp(0.0, 1.0)
            : 1,
        child: child,
      ),
      child: child,
    );
  }
}

/// The name, large, and one line under it.
class _Caption extends StatelessWidget {
  const _Caption({required this.card, required this.more, required this.named});

  /// The name is here; else it stands under every card.
  final bool named;

  final TvFirstCard card;

  /// «▲ Details» stands beside the facts.
  final bool more;

  @override
  Widget build(BuildContext context) {
    final saved = card.progress;
    final quiet = TextStyle(
      fontSize: tvPx(29),
      height: 36 / 29,
      color: TvColours.textSecond,
    );
    return ExcludeSemantics(
      child: AnimatedSwitcher(
        duration: PaMotion.of(context)
            .duration(const Duration(milliseconds: 160)),
        reverseDuration: PaMotion.of(context)
            .duration(const Duration(milliseconds: 80)),
        layoutBuilder: (now, before) => Stack(
          alignment: AlignmentDirectional.topStart,
          children: [...before, ?now],
        ),
        child: Column(
          key: ValueKey(card.id),
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (named) _Name(card.title) else SizedBox(height: tvPx(46)),
            SizedBox(height: tvPx(4)),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: saved == null
                      ? _facts(null, quiet)
                      : LiveProgress(
                          itemId: saved.itemId,
                          builder: (_, live) => _facts(live ?? saved, quiet),
                        ),
                ),
                if (card.onDetails case final open? when card.ring)
                  Opacity(
                    opacity: more ? 1 : 0,
                    child: GestureDetector(
                      key: const ValueKey('tv-first-more'),
                      onTap: open,
                      child: Padding(
                        padding: EdgeInsets.only(left: tvPx(32)),
                        child: Text(
                          '▲ ${context.l10n.homeDetails}',
                          maxLines: 1,
                          style: quiet.copyWith(
                            fontSize: tvPx(25),
                            height: 36 / 25,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _facts(Progress? now, TextStyle style) => Text(
    card.facts(now),
    key: const ValueKey('tv-first-facts'),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: style,
  );
}

/// 57/66; a name longer than that has room for is 38/46, and only then cut.
class _Name extends StatelessWidget {
  const _Name(this.name);

  final String name;

  static TextStyle style(double size, double line) => TextStyle(
    fontSize: tvPx(size),
    height: line / size,
    fontWeight: FontWeight.w700,
    letterSpacing: -.2,
    color: TvColours.text,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final family = DefaultTextStyle.of(context).style;
      final large = TextPainter(
        text: TextSpan(text: name, style: family.merge(style(57, 66))),
        maxLines: 1,
        textScaler: MediaQuery.textScalerOf(context),
        textDirection: Directionality.of(context),
      )..layout();
      final fits = large.width <= box.maxWidth;
      large.dispose();
      return Text(
        name,
        key: const ValueKey('tv-first-name'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: fits ? style(57, 66) : style(38, 66),
      );
    },
  );
}

/// The words begin at the left edge of the card; what does not fit up to the
/// margin of the page is pressed to it.
class _Under extends SingleChildLayoutDelegate {
  const _Under({required this.x, required this.margin});

  final double x;
  final double margin;

  static final _widest = tvPx(900);

  @override
  Size getSize(BoxConstraints constraints) =>
      Size(constraints.maxWidth, tvPx(106));

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: math.min(_widest, constraints.maxWidth - 2 * margin),
      );

  @override
  Offset getPositionForChild(Size size, Size child) => Offset(
    math.max(margin, math.min(x, size.width - margin - child.width)),
    0,
  );

  @override
  bool shouldRelayout(_Under old) => old.x != x || old.margin != margin;
}

/// Over the card: one «Up» away, and seen only while the focus is on it.
class _Details extends StatelessWidget {
  const _Details({
    required this.reachable,
    required this.onFocus,
    required this.onTap,
  });

  /// From the menu the remote goes to the card, past this one.
  final bool reachable;
  final ValueChanged<bool> onFocus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => KFocusable(
    key: const ValueKey('tv-first-details'),
    focusable: reachable,
    onActivate: onTap,
    onFocusChange: onFocus,
    radius: tvPx(33),
    focusScale: 1,
    light: false,
    shadow: false,
    frame: false,
    semanticLabel: context.l10n.homeDetails,
    builder: (context, focused) => IgnorePointer(
      ignoring: !focused,
      child: AnimatedOpacity(
        opacity: focused ? 1 : 0,
        duration: PaMotion.of(context).duration(KMotion.focus),
        child: Container(
          height: tvPx(66),
          alignment: Alignment.center,
          padding: EdgeInsets.symmetric(horizontal: tvPx(32)),
          decoration: BoxDecoration(
            color: TvColours.focus,
            borderRadius: BorderRadius.circular(tvPx(33)),
          ),
          child: ExcludeSemantics(
            child: Text(
              context.l10n.homeDetails,
              style: TextStyle(
                fontSize: tvPx(29),
                fontWeight: FontWeight.w600,
                color: TvColours.onFocus,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
