// SPDX-License-Identifier: MPL-2.0
//
// The frame of every page under Settings (DSN-054): one way back, a large
// title, one calm column in the middle of a wide window. On a TV the page
// keeps the shape of Settings itself: its name stands large on the left,
// the rows stand on the right, straight in the room.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMotion, PaSpectralEdge;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'settings_tiles.dart';
import 'tv_focus.dart' show TvFocus;
import 'whole_words.dart';

/// Widest column of rows that is still read as one line.
const kSettingsMeasure = 760.0;

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.title,
    required this.children,
    this.icon,
    this.about,
    this.scrollKey,
    this.controller,
    this.beside,
    this.maxWidth = kSettingsMeasure,
    this.focusFirst = true,
  });

  final String title;

  /// The sign of the page on a TV.
  final IconData? icon;

  /// One quiet line under the title.
  final String? about;
  final Key? scrollKey;
  final ScrollController? controller;

  /// Stays in place while the rows scroll: beside them on a TV and in a
  /// wide window, over them on a phone (the sample of the subtitles).
  final Widget? beside;
  final double maxWidth;

  /// On a TV the page opens with the remote on its first row.
  final bool focusFirst;
  final List<Widget> children;

  /// From this width of the page [beside] stands beside the rows.
  static const besideFrom = 900.0;

  /// Whether [beside] stands beside the rows in a page of [size]: a wide
  /// one, or a phone on its side, where over them it would leave a strip.
  static bool isWide(Size size) =>
      size.width >= besideFrom || size.height < 480 && size.width >= 600;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _rows = FocusNode(
    debugLabel: 'settings-page',
    canRequestFocus: false,
    skipTraversal: true,
  );
  bool _asked = false;

  /// The row the remote is on, told whole beside the rows (TV).
  final _aim = ValueNotifier<SettingsTvRow?>(null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked || !widget.focusFirst || !KDensity.of(context).isTv) return;
    _asked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !(ModalRoute.isCurrentOf(context) ?? true)) return;
      final scope = FocusScope.of(context);
      // Something of the page asked for it itself.
      if (scope.focusedChild != null) return;
      // By its place on the screen: in the tree the buttons inside a row come
      // before the row (BUG-829).
      TvFocus.firstIn(_rows)?.requestFocus();
    });
  }

  @override
  void dispose() {
    _aim.dispose();
    _rows.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SettingsPageTitle(
    title: widget.title,
    child: Scaffold(
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        bottom: false,
        child: KDensity.of(context).isTv
            ? _tv(context)
            : LayoutBuilder(
                builder: (context, box) =>
                    widget.beside != null && SettingsPage.isWide(box.biggest)
                    ? _wide(context)
                    : _column(context),
              ),
      ),
    ),
  );

  Widget _list(BuildContext context, List<Widget> children) => Focus(
    focusNode: _rows,
    // BUG-713: a node around all the rows is cut at the edge as they scroll,
    // and Windows counts its rows from the cut: a screen reader would see
    // them stand still.
    includeSemantics: false,
    child: FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );

  /// With large text the line under the title scrolls with the rows: the
  /// head would leave them no room.
  static bool _largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(10) > 13;

  Widget _head(BuildContext context, {bool about = true}) {
    final theme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(bottom: widget.beside == null ? 4 : 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconButton(
            tooltip: context.l10n.commonBack,
            onPressed: () => Navigator.of(context).maybePop(),
            color: KColors.textPrimary,
            icon: const BackButtonIcon(),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: WholeWords(
                      widget.title,
                      heading: true,
                      style: theme.headlineLarge,
                    ),
                  ),
                  if (widget.about case final line? when about)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(line, style: settingsAnswerStyle(context)),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Phone, tablet, a computer: one column in the middle.
  Widget _column(BuildContext context) {
    final d = KDensity.of(context);
    final beside = widget.beside;
    // BUG-448: the way back stays while the rows scroll.
    final apart = beside == null && _largeText(context);
    final side = EdgeInsets.fromLTRB(
      d.pageInsets.left,
      0,
      d.pageInsets.right,
      0,
    );
    Widget measure(Widget child) => Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth),
        child: child,
      ),
    );
    final scroll = SingleChildScrollView(
      key: widget.scrollKey,
      controller: widget.controller,
      padding: side.copyWith(top: 16, bottom: d.bottomOf(context) + 90),
      child: measure(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.about case final line? when apart)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(line, style: settingsAnswerStyle(context)),
              ),
            _list(context, widget.children),
          ],
        ),
      ),
    );
    return Column(
      children: [
        Padding(
          padding: side.copyWith(top: d.pageInsets.top),
          child: measure(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _head(context, about: !apart),
                ?beside,
              ],
            ),
          ),
        ),
        Expanded(
          // The rows go out under what stays, not along a hard line.
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [Colors.transparent, KColors.onArt],
              stops: [0, math.min(1, 18 / math.max(1, rect.height))],
            ).createShader(rect),
            child: scroll,
          ),
        ),
      ],
    );
  }

  /// A wide window with something that stays: it on the left, the rows on
  /// the right.
  Widget _wide(BuildContext context) {
    final d = KDensity.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 11,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  d.pageInsets.left,
                  d.pageInsets.top,
                  0,
                  24,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [_head(context), widget.beside!],
                ),
              ),
            ),
            SizedBox(width: d.gap * 2),
            Expanded(
              flex: 10,
              child: SingleChildScrollView(
                key: widget.scrollKey,
                controller: widget.controller,
                padding: EdgeInsets.fromLTRB(
                  0,
                  d.pageInsets.top + 8,
                  d.pageInsets.right,
                  d.bottomOf(context) + 90,
                ),
                child: _list(context, widget.children),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tv(BuildContext context) => SettingsTvPanes(
    scrollKey: widget.scrollKey,
    controller: widget.controller,
    left:
        widget.beside ??
        ExcludeSemantics(
          child: ValueListenableBuilder(
            valueListenable: _aim,
            builder: (context, row, _) => SettingsTvSign(
              icon: widget.icon,
              title: widget.title,
              lines: [?(row?.about ?? widget.about)],
            ),
          ),
        ),
    over: widget.beside == null
        ? null
        : Text(
            widget.title,
            textScaler: headingScaler(context),
            style: Theme.of(context).textTheme.headlineLarge,
          ),
    children: [
      if (widget.beside == null)
        SettingsTvAim(row: _aim, child: _list(context, widget.children))
      else
        _list(context, widget.children),
    ],
  );
}

/// A TV: a quiet left half and the rows on the right (DSN-053, DSN-054).
class SettingsTvPanes extends StatelessWidget {
  const SettingsTvPanes({
    super.key,
    required this.left,
    required this.children,
    this.over,
    this.scrollKey,
    this.controller,
  });

  /// Not read out: the rows say the same.
  final Widget left;

  /// Stands over [left].
  final Widget? over;
  final Key? scrollKey;
  final ScrollController? controller;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Of 1920: the words to 720, the rows from 880 (10.11).
        Expanded(
          flex: 868,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              d.safeTop(context),
              MediaQuery.sizeOf(context).width * .07,
              24,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (over case final o?)
                  Padding(padding: const EdgeInsets.only(bottom: 16), child: o),
                // What does not fit (large text) scrolls with the focus.
                Expanded(child: SingleChildScrollView(child: left)),
              ],
            ),
          ),
        ),
        Expanded(
          flex: 1052,
          child: SingleChildScrollView(
            key: scrollKey,
            controller: controller,
            // Room for the ring of a button at the edge.
            padding: EdgeInsets.fromLTRB(
              6,
              d.safeTop(context),
              d.pageInsets.right,
              d.bottomOf(context) + 60,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
  }
}

/// What the rows on the right are about, large: a sign on a quiet disc of
/// dark glass, the name, and a few words. No ring: that one is the main
/// action and its progress, and the brightest thing here is the row in
/// focus.
class SettingsTvSign extends StatelessWidget {
  const SettingsTvSign({
    super.key,
    required this.title,
    this.icon,
    this.lines = const [],
  });

  final String title;
  final IconData? icon;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    const disc = 80.0;
    return AnimatedSwitcher(
      duration: PaMotion.of(context).fast,
      layoutBuilder: (current, before) =>
          Stack(alignment: Alignment.topLeft, children: [...before, ?current]),
      child: Column(
        key: ValueKey(title),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: MediaQuery.sizeOf(context).height * .1),
          if (icon case final sign?) ...[
            SizedBox.square(
              dimension: disc,
              child: PaSpectralEdge(
                radius: disc,
                light: PaEdgeLight.quiet,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: KColors.lens,
                  ),
                  child: Icon(sign, size: 36, color: KColors.onArt),
                ),
              ),
            ),
            const SizedBox(height: 20),
          ],
          WholeWords(
            title,
            style: theme.displayMedium?.copyWith(
              fontSize: 24,
              height: 56 / 48,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                line,
                style: theme.bodyLarge?.copyWith(
                  color: KColors.textSecondary,
                  fontSize: 14.5,
                  height: 40 / 29,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
