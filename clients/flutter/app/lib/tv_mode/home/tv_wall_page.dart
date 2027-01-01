// SPDX-License-Identifier: MPL-2.0
//
// Everything a row of Home could not take (DSN-065, docs/design/tv-mode.md
// 10.1): «Все начатые» — films, episodes and recordings together — and the
// favourites, films and shows together. The same wall as the library's
// (10.2): posters, the words only under the one in focus. «OK» does what it
// does in the row.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../integration/library.dart' show Progress;
import '../../sync/live_progress.dart';
import '../../theme/kinolune_theme.dart' show KDensity, KMotion;
import '../../widgets/focusable.dart' show PlacedByPage;
import '../parts/tv_parts.dart';
import '../shell/tv_top_bar.dart';
import 'focus_return.dart';
import 'tv_first_row.dart';

class TvWallPage extends StatefulWidget {
  const TvWallPage({
    super.key,
    required this.title,
    required this.changes,
    required this.cards,
  });

  /// The heading for so many cards.
  final String Function(BuildContext context, int count) title;

  /// Tells that [cards] are others now.
  final Listenable changes;
  final List<TvFirstCard> Function(BuildContext context) cards;

  @override
  State<TvWallPage> createState() => _TvWallPageState();
}

class _TvWallPageState extends State<TvWallPage> {
  final _nodes = <String, FocusNode>{};

  /// The card with the words, by its id and its place: a film that was
  /// finished leaves, and its neighbour takes the focus.
  String? _at;
  int _place = 0;
  late final _return = FocusReturn(
    (id) => WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_cards.any((c) => c.id == id)) _at = id;
      _settle();
    }),
  );
  List<TvFirstCard> _cards = const [];

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cards = widget.cards(context);
    _at ??= _cards.firstOrNull?.id;
    _return.watch(context);
  }

  /// The card in focus left while the page was under the player: the focus
  /// is given when it is back, not taken from the player.
  void _settle() {
    if (!mounted) return;
    _return.owed = _return.covered ? _at ?? '' : null;
    if (_return.owed != null) return;
    if (_cards.isEmpty) {
      Navigator.of(context).maybePop().ignore();
    } else {
      _nodeOf(_at!).requestFocus();
    }
  }

  @override
  void dispose() {
    _return.dispose();
    widget.changes.removeListener(_changed);
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  FocusNode _nodeOf(String id) =>
      _nodes[id] ??= FocusNode(debugLabel: 'tv-wall-$id');

  void _changed() {
    if (!mounted) return;
    final had = _nodes[_at]?.hasFocus ?? false;
    setState(() => _cards = widget.cards(context));
    if (_cards.isEmpty) return _settle();
    final now = _cards.indexWhere((c) => c.id == _at);
    if (now >= 0) {
      _place = now;
    } else {
      _place = math.min(_place, _cards.length - 1);
      _at = _cards[_place].id;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (had || now < 0) _settle();
      _nodes.removeWhere((id, node) {
        if (_cards.any((c) => c.id == id)) return false;
        node.dispose();
        return true;
      });
    });
  }

  void _focused(int i, BuildContext tile) {
    setState(() {
      _at = _cards[i].id;
      _place = i;
    });
    // With the words under it, in the middle of the screen.
    unawaited(
      Scrollable.ensureVisible(
        tile,
        alignment: .5,
        duration: PaMotion.of(context).duration(KMotion.page),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final side = d.pageInsets.left;
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, box) {
          final gap = tvPx(40);
          final room = box.maxWidth - 2 * side;
          final columns = math.max(
            3,
            ((room + gap) / (tvPx(260) + gap)).floor(),
          );
          final width = (room - (columns - 1) * gap) / columns;
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    side,
                    TvTopBar.bottom + tvPx(29),
                    side,
                    tvPx(33),
                  ),
                  child: Semantics(
                    header: true,
                    child: Text(
                      widget.title(context, _cards.length),
                      key: const ValueKey('tv-wall-title'),
                      style: TextStyle(
                        fontSize: tvPx(46),
                        height: 1.24,
                        fontWeight: FontWeight.w700,
                        color: TvColours.text,
                      ),
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(side, tvPx(12), side, tvPx(96)),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: gap,
                    mainAxisSpacing: tvPx(28),
                    mainAxisExtent: width * 1.5 + tvPx(112),
                  ),
                  delegate: SliverChildBuilderDelegate(
                    childCount: _cards.length,
                    findChildIndexCallback: (key) {
                      final i = _cards.indexWhere(
                        (c) => key == ValueKey('tv-wall-${c.id}'),
                      );
                      return i < 0 ? null : i;
                    },
                    (context, i) => _tile(_cards[i], i, width),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _tile(TvFirstCard c, int i, double width) => PlacedByPage(
    key: ValueKey('tv-wall-${c.id}'),
    child: Builder(
      builder: (tile) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: width,
            height: width * 1.5,
            child: TvFilmCard(
              card: c,
              wide: false,
              node: _nodeOf(c.id),
              autofocus: i == 0,
              onFocus: (f) {
                if (f) _focused(i, tile);
              },
            ),
          ),
          // Below a card that has grown, and its rim.
          SizedBox(height: tvPx(32)),
          if (c.id == _at) Expanded(child: _Words(card: c)),
        ],
      ),
    ),
  );
}

class _Words extends StatelessWidget {
  const _Words({required this.card});

  final TvFirstCard card;

  @override
  Widget build(BuildContext context) {
    final saved = card.progress;
    Widget lines(Progress? now) => ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            card.title,
            key: const ValueKey('tv-wall-name'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: tvPx(29),
              height: 1.24,
              fontWeight: FontWeight.w600,
              color: TvColours.text,
            ),
          ),
          Text(
            card.facts(now),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: tvPx(25),
              height: 1.24,
              color: TvColours.textSecond,
            ),
          ),
        ],
      ),
    );
    return saved == null
        ? lines(null)
        : LiveProgress(
            itemId: saved.itemId,
            builder: (_, live) => lines(live ?? saved),
          );
  }
}
