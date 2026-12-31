// SPDX-License-Identifier: MPL-2.0
//
// How one page takes the place of another (DSN-061, docs/design/tv-mode.md
// 3.2). On a phone and a computer the new page rises over the old one as a
// whole. On a TV the words are large and stand in the same places, and two
// pages of them showing through each other cannot be read: the old page goes
// out into the light of the room first, then the new one comes up. The room
// itself, the same under both, does not change.
//
// A page with a large picture says which of its parts are words ([KPageWords],
// through FilmWords): its picture comes at once and stands still. When the
// page before showed the same one, as Home does, nothing is seen to change
// but the words.

import 'package:material_ui/material_ui.dart';

import 'kinolune_theme.dart';

class KPageChange extends StatefulWidget {
  const KPageChange({
    super.key,
    required this.animation,
    required this.curve,
    required this.page,
    required this.child,
  });

  final Animation<double> animation;

  /// Of the page as a whole, where it rises.
  final Curve curve;

  /// Puts the background of the page behind its content.
  final Widget Function(Widget content) page;
  final Widget child;

  /// The old page is out by here: 160 of 400 ms. On the way back the page
  /// that closes goes out as fast.
  static const out = .4;

  @override
  State<KPageChange> createState() => _KPageChangeState();
}

class _KPageChangeState extends State<KPageChange> {
  CurvedAnimation? _room, _words;
  late Animation<double> _whole;

  /// Its parts fade by themselves.
  bool _parted = false;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(KPageChange old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation || old.curve != widget.curve) {
      _room?.dispose();
      _words?.dispose();
      _listen();
    }
  }

  void _listen() {
    final a = widget.animation;
    _whole = a.drive(CurveTween(curve: widget.curve));
    _room = CurvedAnimation(
      parent: a,
      curve: const Interval(0, KPageChange.out),
      reverseCurve: const Interval(0, 1 - KPageChange.out),
    );
    _words = CurvedAnimation(
      parent: a,
      curve: const Interval(KPageChange.out, 1, curve: Curves.easeOut),
      reverseCurve: const Interval(1 - KPageChange.out, 1),
    );
  }

  @override
  void dispose() {
    _room?.dispose();
    _words?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tv = KDensity.of(context).isTv;
    final rise = _whole.drive(
      Tween(
        begin: Offset(0, tv ? 0 : KPageTransitionsBuilder.rise),
        end: Offset.zero,
      ),
    );
    final words = tv ? _words! : kAlwaysCompleteAnimation;
    final rest = _Rest(words, this);
    // The same tree on every screen: a computer enters the TV mode with its
    // pages open, and they keep their state.
    return FadeTransition(
      key: const ValueKey('page-transition'),
      opacity: tv ? _room! : _whole,
      child: SlideTransition(
        position: rise,
        child: widget.page(
          KPageWords._(
            words: words,
            state: this,
            child: FadeTransition(
              opacity: rest,
              alwaysIncludeSemantics: true,
              child: SlideTransition(
                position: rest.drive(
                  Tween(
                    begin: const Offset(0, KPageTransitionsBuilder.rise),
                    end: Offset.zero,
                  ),
                ),
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The page around its words: there from the start when they fade by
/// themselves, which is known once it is built.
class _Rest extends Animation<double> with AnimationWithParentMixin<double> {
  _Rest(this.parent, this._state);

  @override
  final Animation<double> parent;
  final _KPageChangeState _state;

  @override
  double get value => _state._parted ? 1 : parent.value;
}

/// Tells the words of a page when to come up.
class KPageWords extends InheritedWidget {
  const KPageWords._({
    required this.words,
    required this._state,
    required super.child,
  });

  final Animation<double> words;
  final _KPageChangeState _state;

  /// For a part of the page around [context] that fades by itself: the rest
  /// of the page is there from the start. Null outside a page.
  static Animation<double>? take(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<KPageWords>();
    scope?._state._parted = true;
    return scope?.words;
  }

  @override
  bool updateShouldNotify(KPageWords old) => false;
}
