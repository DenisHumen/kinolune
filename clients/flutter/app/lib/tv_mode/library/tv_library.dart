// SPDX-License-Identifier: MPL-2.0
//
// Films and shows on a TV (DSN-066, docs/design/tv-mode.md 10.2): a name, a
// number and a wall of posters. One button on the right says in words how
// they are chosen and opens a sheet with everything there is to choose.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../../l10n/l10n.dart';
import '../../theme/kinolune_theme.dart' show KDensity, KMotion;
import '../../widgets/focusable.dart';
import '../parts/tv_aside.dart';
import '../parts/tv_parts.dart';
import '../tv_root.dart';

TextStyle _text(double size, {Color? color, FontWeight? weight}) => TextStyle(
  fontSize: tvPx(size),
  height: 1.24,
  fontWeight: weight ?? FontWeight.w500,
  color: color ?? TvColours.text,
);

/// The name of the page, how many there are, and the button of the choice.
class TvLibraryHead extends StatelessWidget {
  const TvLibraryHead({
    super.key,
    required this.title,
    required this.count,
    required this.choice,
    required this.reachable,
    required this.last,
    required this.onFocus,
    required this.onOpen,
    this.empty = false,
  });

  final String title;
  final int? count;

  /// «Recently added · unwatched».
  final String choice;

  /// Nothing to sort or to choose from: no button.
  final bool empty;

  /// From the menu the remote goes to a poster, past the button.
  final bool reachable;
  final FocusNode? Function() last;
  final ValueChanged<bool> onFocus;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        MediaQuery.paddingOf(context).top + tvPx(29),
        d.pageInsets.right,
        tvPx(33),
      ),
      child: Row(
        children: [
          Text(title, style: _text(46, weight: FontWeight.w700)),
          if (count case final n?) ...[
            SizedBox(width: tvPx(24)),
            Text('$n', style: _text(31, color: TvColours.textSecond)),
          ],
          SizedBox(width: tvPx(40)),
          if (!empty)
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TvAside(
                  last: last,
                  child: KFocusable(
                    key: const ValueKey('tv-library-choice'),
                    focusable: reachable,
                    onActivate: onOpen,
                    onFocusChange: onFocus,
                    radius: tvPx(33),
                    focusScale: 1,
                    light: false,
                    shadow: false,
                    frame: false,
                    semanticLabel: choice,
                    builder: (context, focused) => TvMatte(
                      focused: focused,
                      radius: tvPx(33),
                      padding: EdgeInsets.symmetric(horizontal: tvPx(32)),
                      child: SizedBox(
                        height: tvPx(66),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: ExcludeSemantics(
                                child: Text(
                                  choice,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: _text(
                                    29,
                                    color: TvMatte.ink(focused: focused),
                                  ),
                                ),
                              ),
                            ),
                            SizedBox(width: tvPx(12)),
                            Icon(
                              Icons.expand_more_rounded,
                              size: tvPx(36),
                              color: TvMatte.ink(focused: focused),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A line of the sheet.
@immutable
class TvChoice {
  const TvChoice({
    required this.id,
    required this.label,
    required this.chosen,
    required this.onTap,
    this.icon,
  });

  final String id;
  final String label;
  final bool chosen;
  final VoidCallback? onTap;

  /// Instead of the tick of a chosen one.
  final IconData? icon;
}

/// Opens the sheet over the page. [groups] is asked again whenever [changes]
/// says so: a choice works at once, the wall behind it is already new. False
/// where there is no TV mode.
bool showTvChoices(
  BuildContext context, {
  required String title,
  required Listenable changes,
  required List<(String, List<TvChoice>)> Function() groups,
}) {
  final root = TvRoot.maybeOf(context);
  if (root == null) return false;
  return root.show(
    TvSlot.sheet,
    (_) => _Sheet(
      title: title,
      changes: changes,
      groups: groups,
      close: () => root.hide(TvSlot.sheet),
    ),
  );
}

class _Sheet extends StatelessWidget {
  const _Sheet({
    required this.title,
    required this.changes,
    required this.groups,
    required this.close,
  });

  final String title;
  final Listenable changes;
  final List<(String, List<TvChoice>)> Function() groups;
  final VoidCallback close;

  @override
  Widget build(BuildContext context) {
    final motion = PaMotion.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            key: const ValueKey('tv-sheet-away'),
            behavior: HitTestBehavior.opaque,
            onTap: close,
            // The wall stays in sight: it answers to every choice.
            child: ColoredBox(color: TvColours.room.withValues(alpha: .3)),
          ),
        ),
        Positioned(
          right: tvPx(80),
          top: tvPx(60),
          bottom: tvPx(60),
          width: tvPx(640),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: motion.duration(KMotion.focus),
            curve: Curves.easeOutCubic,
            builder: (context, t, child) => Opacity(
              opacity: t,
              child: Transform.scale(
                scale: .96 + .04 * t,
                alignment: Alignment.topRight,
                child: child,
              ),
            ),
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: title,
              child: TvGlass(
                key: const ValueKey('tv-sheet'),
                place: TvGlassPlace.menu,
                padding: EdgeInsets.symmetric(horizontal: tvPx(32)),
                child: ListenableBuilder(
                  listenable: changes,
                  builder: (context, _) {
                    final all = groups();
                    final main = math.max(
                      0,
                      all.indexWhere((x) => x.$1.isNotEmpty),
                    );
                    return SingleChildScrollView(
                      padding: EdgeInsets.symmetric(vertical: tvPx(32)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (g, (name, lines)) in all.indexed) ...[
                            if (name.isNotEmpty)
                              Padding(
                                padding: EdgeInsets.only(
                                  top: g == 0 ? 0 : tvPx(24),
                                  bottom: tvPx(12),
                                ),
                                child: Semantics(
                                  header: true,
                                  child: Text(
                                    name,
                                    style: _text(
                                      25,
                                      color: TvColours.textSecond,
                                    ),
                                  ),
                                ),
                              ),
                            for (final (i, c) in lines.indexed)
                              _Line(
                                choice: c,
                                first:
                                    g == main &&
                                    (c.chosen ||
                                        i == 0 && !lines.any((x) => x.chosen)),
                              ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.choice, required this.first});

  final TvChoice choice;

  /// The remote starts here.
  final bool first;

  /// BUG-686: a neighbour or the heading over the line stays in sight, and
  /// the line does not stand on the edge of the glass.
  void _inSight(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final line = context.findRenderObject();
      final view = RenderAbstractViewport.maybeOf(line);
      final p = Scrollable.maybeOf(context)?.position;
      if (line == null || view == null || p == null) return;
      final room = tvPx(96);
      final low = view.getOffsetToReveal(line, 1).offset + room;
      final high = view.getOffsetToReveal(line, 0).offset - room;
      if (low > high) return;
      final to = p.pixels
          .clamp(low, high)
          .clamp(p.minScrollExtent, p.maxScrollExtent);
      if ((to - p.pixels).abs() < .5) return;
      final motion = PaMotion.of(context);
      if (motion.reduceMotion) {
        p.jumpTo(to);
      } else {
        unawaited(
          p.animateTo(to, duration: KMotion.focus, curve: motion.standard),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: tvPx(8)),
    child: KFocusable(
      key: ValueKey('tv-choice-${choice.id}'),
      autofocus: first,
      onActivate: choice.onTap,
      onFocusChange: (on) {
        if (on) _inSight(context);
      },
      radius: tvPx(20),
      focusScale: 1,
      light: false,
      shadow: false,
      frame: false,
      selected: choice.chosen,
      semanticLabel: choice.label,
      builder: (context, focused) => TvMatte(
        focused: focused,
        chosen: choice.chosen,
        radius: tvPx(20),
        padding: EdgeInsets.symmetric(horizontal: tvPx(24)),
        child: SizedBox(
          height: tvPx(72),
          child: Row(
            children: [
              Expanded(
                child: ExcludeSemantics(
                  child: Text(
                    choice.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _text(29, color: TvMatte.ink(focused: focused)),
                  ),
                ),
              ),
              if (choice.chosen)
                Icon(
                  choice.icon ?? Icons.check_rounded,
                  size: tvPx(36),
                  color: TvMatte.ink(focused: focused),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The mark the wall has jumped to, large over its middle for a moment.
class TvMarkSaid extends StatelessWidget {
  const TvMarkSaid({super.key, required this.label});

  final ValueListenable<String?> label;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<String?>(
      valueListenable: label,
      builder: (context, words, _) => AnimatedSwitcher(
        duration: PaMotion.of(context)
            .duration(const Duration(milliseconds: 160)),
        child: words == null
            ? const SizedBox.shrink()
            : Center(
                child: TvGlass(
                  key: const ValueKey('tv-mark-said'),
                  place: TvGlassPlace.menu,
                  radius: tvPx(60),
                  padding: EdgeInsets.symmetric(horizontal: tvPx(56)),
                  child: SizedBox(
                    height: tvPx(120),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        words,
                        maxLines: 1,
                        style: _text(57, weight: FontWeight.w700),
                      ),
                    ),
                  ),
                ),
              ),
      ),
    ),
  );
}

/// What the button says: [sort], then what is picked.
String tvChoiceWords(AppLocalizations l, String sort, List<String> picked) =>
    [sort, ...picked].join(' · ');
