// SPDX-License-Identifier: MPL-2.0
//
// The top bar of a TV (DSN-064, docs/design/tv-mode.md 9): who watches on
// the left, the search and the sections in one capsule in the middle, the
// settings and the clock on the right. No logo, no strip under it: the
// picture of the page goes on behind the glass.
//
// A tired thumb does not open every section on its way: one opens when the
// focus has stood on it for [TvTopBar.dwell], or at once with «OK». The
// search and the settings open only with «OK».
//
// Down the page the bar leaves; it comes back with the focus, at the top of
// the page or under the mouse.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import '../../l10n/l10n.dart';
import '../../network/network_panel.dart';
import '../../os_update/os_update_ui.dart';
import '../../profiles/profile_avatar.dart';
import '../../profiles/profile_picker.dart';
import '../../services/app_services.dart';
import '../../shell/app_shell.dart';
import '../../theme/kinolune_theme.dart' show KDensity;
import '../../widgets/focusable.dart';
import '../../widgets/logo.dart';
import '../parts/tv_parts.dart';
import 'tv_clock.dart';
import 'tv_now_playing.dart';

class TvTopBar extends StatefulWidget {
  const TvTopBar({super.key, required this.shell});

  /// Where the person who watches stands, global: the circle picked in «Кто
  /// смотрит?» flies there. Null: the bar is not laid out, or nobody is there.
  static Rect? get who {
    final box = _WhoState._latest?.context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize
        ? Rect.fromPoints(
            box.localToGlobal(Offset.zero),
            box.localToGlobal(box.size.bottomRight(Offset.zero)),
          )
        : null;
  }

  final AppShellState shell;

  /// The top edge and the height of the capsules, points of the canvas.
  static final top = tvPx(60);
  static final height = tvPx(72);

  /// Where the pages begin.
  static double get bottom => top + height;

  /// The dark goes on below them, over a page that has run under the bar.
  static const shade = 40.0;

  /// How long the focus stands on a section before it opens.
  static const dwell = Duration(milliseconds: 400);

  @override
  State<TvTopBar> createState() => _TvTopBarState();
}

class _TvTopBarState extends State<TvTopBar> {
  AppShellState get _shell => widget.shell;

  Timer? _dwell;

  /// The section the focus stands on and which is not open yet.
  Section? _waits;

  /// The focus is in the bar.
  bool _in = false;

  /// The mouse is at the top edge.
  bool _near = false;

  @override
  void dispose() {
    _dwell?.cancel();
    super.dispose();
  }

  void _stand(Section s, bool focused) {
    if (!focused) {
      if (_waits == s) _forget();
      return;
    }
    _forget();
    if (s == _shell.section || !_opensByItself(s)) return;
    _waits = s;
    _dwell = Timer(TvTopBar.dwell, () {
      _waits = null;
      if (mounted) _shell.select(s);
    });
  }

  void _forget() {
    _dwell?.cancel();
    _dwell = null;
    _waits = null;
  }

  static bool _opensByItself(Section s) =>
      s != Section.search && s != Section.settings;

  /// «OK»: the section and its page. On the open one with a page of a title
  /// or a list scrolled down first back to its start (BUG-025).
  void _press(Section s) {
    _forget();
    final open = s == _shell.tab;
    final stays =
        open &&
        (_shell.barsOver.value || (_shell.navigatorOf(s)?.canPop() ?? false));
    _shell.select(s);
    if (!stays) _shell.enterTvPage();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // «Down» does not wait either: the page under the word the person reads.
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowDown) {
      final waits = _waits;
      if (waits != null) {
        _forget();
        _shell.select(waits);
        _shell.enterTvPage();
        return KeyEventResult.handled;
      }
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final right = event.logicalKey == LogicalKeyboardKey.arrowRight;
    if (!right && event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    // The sections scroll, and a move of the page never leaves such a row
    // ([TvFocus]): here it goes on to the settings and the clock.
    final all = _inOrder(node);
    final at = all.indexWhere((n) => n.hasPrimaryFocus);
    final next = right ? at + 1 : at - 1;
    if (at < 0 || next < 0) return KeyEventResult.ignored;
    if (next == all.length) {
      return event is KeyDownEvent && _shell.enterTvMini()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      all[next],
      alignmentPolicy: right
          ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
          : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    UiSounds.play(UiSound.focus);
    return KeyEventResult.handled;
  }

  /// The places of the bar from left to right. A section scrolled out of the
  /// capsule may lie under the clock: the sections stay between the two ends.
  static List<FocusNode> _inOrder(FocusNode bar) {
    final middle = bar.rect.center.dx;
    int part(FocusNode n) =>
        Scrollable.maybeOf(n.context!, axis: Axis.horizontal) != null
        ? 0
        : n.rect.center.dx < middle
        ? -1
        : 1;
    return [
      for (final n in bar.traversalDescendants)
        if (n.context != null && !n.rect.isEmpty) n,
    ]..sort((a, b) {
      final byPart = part(a).compareTo(part(b));
      return byPart != 0
          ? byPart
          : a.rect.center.dx.compareTo(b.rect.center.dx);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final motion = PaMotion.of(context);
    final margins = KDensity.of(context).pageInsets;
    final tabs = [
      for (final s in _shell.menuSections)
        if (_opensByItself(s)) s,
    ];
    final people = Services.of(context).profileControl;
    final active = people.active;
    final bar = SizedBox(
      height: TvTopBar.height,
      child: FocusTraversalGroup(
        child: CustomMultiChildLayout(
          delegate: _Places(),
          children: [
            LayoutId(
              id: _Place.start,
              // A guest is nobody (DSN-073).
              child: active == null || people.guest
                  ? const Center(
                      widthFactor: 1,
                      child: KinoluneLogo(size: 22, onPicture: true),
                    )
                  : _Who(
                      name: profileName(l, active),
                      picture: ProfileAvatar.of(
                        active,
                        size: TvTopBar.height - tvPx(12),
                      ),
                    ),
            ),
            LayoutId(
              id: _Place.sections,
              child: TvGlass(
                key: const ValueKey('nav-top-glass'),
                place: TvGlassPlace.bar,
                padding: EdgeInsets.all(tvPx(6)),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  // Large type: it moves under the focus, whole words.
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final s in [Section.search, ...tabs]) _tab(l, s),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            LayoutId(
              id: _Place.end,
              child: TvGlass(
                place: TvGlassPlace.bar,
                padding: EdgeInsets.all(tvPx(6)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const TvNowPlaying(),
                    _tab(l, Section.settings),
                    // DIST-032 / DIST-036: Kinolune OS update, Wi-Fi and
                    // network (Linux).
                    const SystemStatusButtons(
                      network: NetworkStatusButton(size: 18),
                    ),
                    const TvClockButton(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return MouseRegion(
      opaque: false,
      hitTestBehavior: HitTestBehavior.translucent,
      onEnter: (_) => setState(() => _near = true),
      onExit: (_) => setState(() => _near = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        onFocusChange: (f) {
          if (!f) _forget();
          setState(() => _in = f);
        },
        child: ValueListenableBuilder<bool>(
          valueListenable: _shell.barsOver,
          builder: (context, over, child) {
            final away = over && !_in && !_near;
            return AnimatedSlide(
              key: const ValueKey('tv-top-bar'),
              offset: Offset(0, away ? -.5 : 0),
              duration: motion.duration(const Duration(milliseconds: 200)),
              curve: Curves.easeOut,
              child: AnimatedOpacity(
                opacity: away ? 0 : 1,
                duration: motion.duration(const Duration(milliseconds: 200)),
                child: child,
              ),
            );
          },
          child: Stack(
            children: [
              BarShade(
                over: _shell.barsOver,
                height: TvTopBar.bottom + TvTopBar.shade,
              ),
              Positioned(
                left: margins.left,
                right: margins.right,
                top: TvTopBar.top,
                child: bar,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tab(AppLocalizations l, Section s) {
    final word = _opensByItself(s);
    final open = s == _shell.tab;
    final size = TvTopBar.height - tvPx(12);
    return KFocusable(
      key: ValueKey('tv-tab-${s.name}'),
      focusNode: _shell.menuFocus[s],
      autofocus: open,
      onActivate: () => _press(s),
      onFocusChange: (f) => _stand(s, f),
      radius: 999,
      focusScale: 1,
      light: false,
      shadow: false,
      frame: false,
      selected: open,
      semanticLabel: s.label(l),
      builder: (context, focused) => TvMattePlace(
        focused: focused,
        chosen: open,
        child: SizedBox(
          height: size,
          width: word ? null : size,
          child: Center(
            widthFactor: word ? 1 : null,
            child: ExcludeSemantics(
              child: word
                  ? Padding(
                      padding: EdgeInsets.symmetric(horizontal: tvPx(26)),
                      child: Text(
                        s.label(l),
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: tvPx(29),
                          fontWeight: FontWeight.w500,
                          color: TvMatte.ink(focused: focused),
                        ),
                      ),
                    )
                  : Icon(
                      barIcon(s),
                      size: tvPx(36),
                      color: TvMatte.ink(focused: focused),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A place on the glass of the bar: white with the focus, a little lighter
/// when it is the open section, nothing at rest.
class TvMattePlace extends StatelessWidget {
  const TvMattePlace({
    super.key,
    required this.focused,
    required this.chosen,
    required this.child,
  });

  final bool focused;
  final bool chosen;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: PaMotion.of(context).duration(const Duration(milliseconds: 120)),
    decoration: BoxDecoration(
      color: focused
          ? TvColours.focus
          : TvColours.text.withValues(alpha: chosen ? .16 : 0),
      borderRadius: BorderRadius.circular(999),
    ),
    child: child,
  );
}

/// The profile; «OK» asks who watches.
class _Who extends StatefulWidget {
  const _Who({required this.name, required this.picture});

  final String name;
  final Widget picture;

  @override
  State<_Who> createState() => _WhoState();
}

class _WhoState extends State<_Who> {
  static _WhoState? _latest;

  @override
  void initState() {
    super.initState();
    _latest = this;
  }

  @override
  void dispose() {
    if (identical(_latest, this)) _latest = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => KFocusable(
    key: const ValueKey('nav-tv-profile'),
    onActivate: () => Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(builder: (_) => const ProfilePickerScreen()),
    ),
    radius: 999,
    focusScale: 1,
    light: false,
    shadow: false,
    frame: false,
    // The rim is outside of the picture.
    clip: false,
    semanticLabel: '${context.l10n.profilesWhoIsWatching} ${widget.name}',
    builder: (context, focused) => TvRim(
      focused: focused,
      radius: TvTopBar.height / 2,
      child: SizedBox.square(
        dimension: TvTopBar.height,
        child: Center(child: widget.picture),
      ),
    ),
  );
}

enum _Place { start, sections, end }

/// The sections stand in the middle of the screen; when they do not fit
/// there, close to the profile, and scroll when even that is too narrow.
class _Places extends MultiChildLayoutDelegate {
  static final _gap = tvPx(24);

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(size);
    final start = layoutChild(_Place.start, loose);
    final end = layoutChild(_Place.end, loose);
    final from = start.width + _gap;
    final to = size.width - end.width - _gap;
    final sections = layoutChild(
      _Place.sections,
      BoxConstraints(maxWidth: math.max(to - from, 0), maxHeight: size.height),
    );
    final middle = (size.width - sections.width) / 2;
    final fits = middle >= from && middle + sections.width <= to;
    double y(Size s) => (size.height - s.height) / 2;
    positionChild(_Place.start, Offset(0, y(start)));
    positionChild(_Place.end, Offset(size.width - end.width, y(end)));
    positionChild(_Place.sections, Offset(fits ? middle : from, y(sections)));
  }

  @override
  bool shouldRelayout(_Places oldDelegate) => false;
}
