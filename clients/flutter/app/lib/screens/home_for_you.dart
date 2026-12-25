// SPDX-License-Identifier: MPL-2.0
//
// The row «Для вас сейчас» of Home (DSN-018, docs/design/recommendations.md
// §10): what this profile watches here at this time of the day, and why.
// One line under the heading says the reason: the one most cards share, and
// that of a card while the pointer or the remote is on it. On a phone a
// card's own reason is in its menu, over «Не интересно».
//
// Nothing on Home moves because of the row: it comes or goes only while its
// place is outside of the screen or Home is behind another page
// ([ForYouController]).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../library/for_you.dart';
import '../library/for_you_text.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/undo_snack.dart';
import 'library_item_menu.dart';
import 'routes.dart';

class HomeForYouRow extends StatefulWidget {
  const HomeForYouRow({
    super.key,
    required this.changes,
    required this.onFocus,
  });

  /// The library changed.
  final Listenable changes;

  /// A card is pointed at: the banner of Home shows its title.
  final void Function(LibraryItem item, bool focused) onFocus;

  @override
  State<HomeForYouRow> createState() => _HomeForYouRowState();
}

class _HomeForYouRowState extends State<HomeForYouRow> {
  late AppServices _services;
  ForYouController? _forYou;
  ValueListenable<TickerModeData>? _shown;
  ScrollPosition? _page;

  /// The line under the heading.
  final _note = ValueNotifier<String?>(null);

  /// The card under the pointer or the remote.
  String? _pointed;

  /// By title: where a card is, and the way to its focus.
  final _cards = <String, FocusNode>{};

  /// On a TV «Отменить» stands where the card was: a remote cannot reach a
  /// message at the edge of the screen.
  ForYouDismissed? _undo;
  Timer? _undoGone;
  final _undoFocus = FocusNode(debugLabel: 'for-you-undo');

  Timer? _look;
  bool _pruning = false;

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_changed);
  }

  @override
  void didUpdateWidget(HomeForYouRow old) {
    super.didUpdateWidget(old);
    if (identical(old.changes, widget.changes)) return;
    old.changes.removeListener(_changed);
    widget.changes.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _services = Services.of(context);
    final forYou = _services.forYou;
    if (!identical(forYou, _forYou)) {
      _leave();
      _forYou = forYou
        ..addListener(_rowChanged)
        ..mayChange = _mayChange;
      // Not while the tree is being built.
      scheduleMicrotask(() {
        if (mounted && _onScreen) forYou.opened();
      });
    }
    final shown = TickerMode.getValuesNotifier(context);
    if (!identical(shown, _shown)) {
      _shown?.removeListener(_openedOrClosed);
      _shown = shown..addListener(_openedOrClosed);
    }
    final page = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (!identical(page, _page)) {
      _page?.removeListener(_scrolled);
      _page = page?..addListener(_scrolled);
    }
    _sayWhy();
    _lookAgain();
  }

  void _leave() {
    final forYou = _forYou;
    if (forYou == null) return;
    forYou.removeListener(_rowChanged);
    if (forYou.mayChange == _mayChange) forYou.mayChange = null;
  }

  @override
  void dispose() {
    widget.changes.removeListener(_changed);
    _shown?.removeListener(_openedOrClosed);
    _page?.removeListener(_scrolled);
    _leave();
    _look?.cancel();
    _undoGone?.cancel();
    _undoFocus.dispose();
    _note.dispose();
    for (final n in _cards.values) {
      n.dispose();
    }
    super.dispose();
  }

  // ---------------------------------------------------- what may change now

  /// Home is in front: not another section, no page over it.
  bool get _onScreen => _shown?.value.enabled ?? true;

  void _openedOrClosed() {
    final forYou = _forYou;
    if (forYou == null) return;
    // It may be told in the middle of a build.
    scheduleMicrotask(() {
      if (!mounted) return;
      if (_onScreen) {
        _prune();
        forYou.opened();
        _lookAgain();
      } else {
        _undoOver();
        forYou.closed();
      }
    });
  }

  bool _mayChange({required bool sameHeight}) {
    if (!mounted || !_onScreen) return true;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return true;
    final top = box.localToGlobal(Offset.zero).dy;
    if (top >= MediaQuery.sizeOf(context).height) return true;
    // Above the screen: what is under it must stay where it is.
    return sameHeight && box.size.height > 0 && top + box.size.height <= 0;
  }

  void _changed() {
    _forYou?.changed();
    if (_onScreen) _prune();
  }

  /// A title watched, begun or taken away meanwhile leaves the row.
  void _prune() {
    final forYou = _forYou;
    if (forYou == null || _pruning || forYou.row.items.isEmpty) return;
    _pruning = true;
    final library = _services.library;
    final watched = _services.watchedTitles;
    unawaited(
      forYou
          .prune((item, counted) async {
            if (watched.contains(item.id)) return true;
            final p = await library.progress(item.id);
            if (p != null && p.updatedAt.isAfter(counted)) return true;
            return await library.item(item.id) == null;
          })
          .whenComplete(() => _pruning = false),
    );
  }

  void _rowChanged() {
    if (!mounted) return;
    setState(() {
      final here = {for (final i in _forYou!.row.items) i.item.id};
      if (here.contains(_undo?.item.id)) {
        _undoGone?.cancel();
        _undo = null;
      }
      if (!here.contains(_pointed)) _pointed = null;
      // The focus does not go down with its card.
      if (_cards.entries.any(
        (c) => !here.contains(c.key) && c.value.hasFocus,
      )) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
    });
    _sayWhy();
    _lookAgain();
    // After the frame that no longer has them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final here = {for (final i in _forYou!.row.items) i.item.id};
      _cards.removeWhere((id, node) {
        if (here.contains(id)) return false;
        node.dispose();
        return true;
      });
    });
  }

  // ------------------------------------------------------------ the reason

  void _point(LibraryItem item, bool on) {
    widget.onFocus(item, on);
    if (on) {
      _pointed = item.id;
    } else if (_pointed == item.id) {
      _pointed = null;
    }
    _sayWhy();
  }

  /// The focus goes from card to card through nothing, and may be told in
  /// the middle of a build: the line follows a moment later.
  void _sayWhy() => scheduleMicrotask(() {
    final row = _forYou?.row;
    if (!mounted || row == null) return;
    final l = context.l10n;
    final at = row.items.where((i) => i.item.id == _pointed).firstOrNull;
    _note.value = forYouReasonText(l, at == null ? row.reason : at.reason);
  });

  // ------------------------------------------------------- what was looked at

  void _scrolled() {
    _forYou?.settle();
    _lookAgain();
  }

  /// A second without scrolling: what is on the screen has been seen.
  void _lookAgain() {
    _look?.cancel();
    _look = null;
    if (!_onScreen || (_forYou?.row.items.isEmpty ?? true)) return;
    _look = Timer(const Duration(seconds: 1), _looked);
  }

  void _looked() {
    if (!mounted || !_onScreen) return;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final screen = Offset.zero & MediaQuery.sizeOf(context);
    final seen = [
      for (final MapEntry(key: id, value: node) in _cards.entries)
        if (node.context?.findRenderObject() case final RenderBox box
            when box.attached && box.hasSize)
          // Its middle is there: half of the picture and more.
          if (screen.contains(box.localToGlobal(box.size.center(Offset.zero))))
            id,
    ];
    if (seen.isNotEmpty) unawaited(_forYou?.seen(seen));
  }

  // --------------------------------------------------------- «Не интересно»

  Future<void> _dismiss(LibraryItem item, {required bool similar}) async {
    final forYou = _forYou;
    if (forYou == null) return;
    final l = context.l10n;
    final tv = KDensity.of(context).isTv;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final gone = await forYou.dismiss(item, similar: similar);
    if (gone == null) return;
    if (tv && mounted) {
      setState(() => _undo = gone);
      _undoGone?.cancel();
      _undoGone = Timer(kUndoSnackDuration, _undoOver);
      _focusLater(() => _undoFocus);
      return;
    }
    _focusAt(gone.index);
    final undone = await showUndoSnack(
      messenger,
      message: similar ? l.forYouLessLikeThisDone : l.forYouNotInterestedDone,
      undoLabel: l.commonUndo,
    );
    if (undone) await _takeBack(gone);
  }

  Future<void> _takeBack(ForYouDismissed gone) async {
    await _forYou?.undo(gone);
    if (mounted) _focusAt(gone.index);
  }

  /// The place of «Отменить» goes to the next card, with the focus.
  void _undoOver() {
    _undoGone?.cancel();
    _undoGone = null;
    final gone = _undo;
    if (gone == null || !mounted) return;
    final focused = _undoFocus.hasFocus;
    if (focused) _undoFocus.unfocus();
    setState(() => _undo = null);
    if (focused) _focusAt(gone.index);
  }

  /// The card that stands at [index] now takes the focus; with a finger
  /// there is no focus to keep.
  void _focusAt(int index) {
    final traditional =
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    if (!KDensity.of(context).isTv && !traditional) return;
    _focusLater(() {
      final items = _forYou?.row.items ?? const [];
      if (items.isEmpty) return null;
      final at = items[math.min(index, items.length - 1)].item.id;
      return _cards[at]?.traversalDescendants.firstOrNull;
    });
  }

  void _focusLater(FocusNode? Function() node) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) node()?.requestFocus();
      });

  @override
  Widget build(BuildContext context) {
    final row = _forYou?.row ?? const ForYouRow();
    final undo = _undo;
    if (row.items.isEmpty && undo == null) return const SizedBox.shrink();
    final d = KDensity.of(context);
    final l = context.l10n;
    final cards = [for (final i in row.items) _card(context, i)];
    if (undo != null) {
      cards.insert(
        math.min(undo.index, cards.length),
        _undoCard(context, undo),
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: d.rowGap),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.axis == Axis.horizontal) _lookAgain();
          return false;
        },
        child: MediaRow(
          title: l.forYouTitle,
          note: _note,
          itemCount: cards.length,
          height:
              d.posterWidth * 1.5 +
              cardCaptionHeight(d, MediaQuery.textScalerOf(context)) +
              (d.isTv ? 12 : 6),
          itemBuilder: (context, i) => cards[i],
        ),
      ),
    );
  }

  Widget _card(BuildContext context, ForYouItem i) {
    final d = KDensity.of(context);
    final item = i.item;
    final reason = forYouReasonText(context.l10n, i.reason);
    return Focus(
      key: ValueKey('for-you-${item.id}'),
      focusNode: _cards[item.id] ??= FocusNode(
        debugLabel: 'for-you-card',
        canRequestFocus: false,
        skipTraversal: true,
      ),
      includeSemantics: false,
      child: PosterCard(
        item: item,
        width: d.posterWidth,
        spokenNote: reason,
        onFocus: (f) => _point(item, f),
        onHighlight: d.isDesktop || defaultTargetPlatform == TargetPlatform.iOS
            ? (h) => _point(item, h)
            : null,
        preview: false,
        onTap: () => openItem(context, item),
        onContextMenu: (p) => showLibraryItemMenu(
          context,
          item,
          position: p,
          forYou: ForYouPlace(
            reason: reason,
            onDismiss: ({required similar}) =>
                unawaited(_dismiss(item, similar: similar)),
          ),
        ),
      ),
    );
  }

  Widget _undoCard(BuildContext context, ForYouDismissed gone) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    return SizedBox(
      key: const ValueKey('for-you-undo'),
      width: d.posterWidth,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          KFocusable(
            focusNode: _undoFocus,
            onActivate: () => unawaited(_takeBack(gone)),
            semanticLabel: '${l.forYouNotInterestedDone}. ${l.commonUndo}',
            light: false,
            focusScale: 1,
            builder: (context, focused) {
              final ink = focused ? KColors.focusLabel : KColors.textPrimary;
              return AspectRatio(
                aspectRatio: 2 / 3,
                child: ColoredBox(
                  color: focused ? KColors.focusFill : KColors.hover,
                  child: ExcludeSemantics(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.undo_rounded, color: ink, size: 32),
                        const SizedBox(height: 8),
                        Text(
                          l.commonUndo,
                          style: theme.titleMedium?.copyWith(color: ink),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          ExcludeSemantics(
            child: Text(
              l.forYouNotInterestedDone,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.titleSmall,
            ),
          ),
        ],
      ),
    );
  }
}
