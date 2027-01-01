// SPDX-License-Identifier: MPL-2.0
//
// The shapes of what is being read (DSN-054, DSN-021): each page shows its
// own, in the places and of the sizes of what will come, so that nothing
// jumps. They come after 0.2 s, breathe and rest with [PaWaiting]: one on a
// page says it is loading, the shapes themselves say nothing.
//
// - [WaitingShape], [WaitingLine]: a picture, a line of words.
// - [WaitingCard], [WaitingRow], [WaitingWall]: cards as [MediaRow] and the
//   grids lay them out.
// - [WaitingFields], [WaitingQr]: a form, a code to sign in with.
// - [WaitingWords]: a name, its facts and the main button over a picture.
// - [WaitingRows]: what a search will bring.
// Rows of a working page are `WorkWaiting` (work_page.dart).

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'cards.dart' show cardCaptionHeight;
import 'focusable.dart' show lensButtonHeight;

/// A place something will stand in: matte glass lit from above, with a hair
/// of light along the edge of a picture.
class WaitingShape extends StatelessWidget {
  const WaitingShape({super.key, this.width, this.height, this.radius});

  final double? width;
  final double? height;

  /// By default that of a card.
  final double? radius;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(
        radius ?? KDensity.of(context).cardRadius,
      ),
      border: radius == null
          ? Border.all(color: KColors.overlay(.05), width: .5)
          : null,
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [KColors.overlay(.12), KColors.overlay(.05)],
      ),
    ),
  );
}

/// A line of words: as tall as a line of [style] with the system text size.
class WaitingLine extends StatelessWidget {
  const WaitingLine({super.key, required this.width, this.style});

  final double width;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final size = style?.fontSize ?? DefaultTextStyle.of(context).style.fontSize;
    final bar = MediaQuery.textScalerOf(context).scale(size ?? 14) * .72;
    return Stack(
      alignment: AlignmentDirectional.centerStart,
      children: [
        Text('', style: style, maxLines: 1),
        WaitingShape(width: width, height: bar, radius: bar / 2),
      ],
    );
  }
}

/// A picture with two lines under it, as wide as it is let.
class WaitingCard extends StatelessWidget {
  const WaitingCard({super.key, required this.aspect, this.captioned = true});

  /// Width to height of the picture.
  final double aspect;
  final bool captioned;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    Widget line(double share, double size, double height) => SizedBox(
      height: scaler.scale(size) * height,
      child: FractionallySizedBox(
        alignment: AlignmentDirectional.centerStart,
        widthFactor: share,
        heightFactor: .55,
        child: WaitingShape(radius: scaler.scale(size) / 2),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        AspectRatio(aspectRatio: aspect, child: const WaitingShape()),
        if (captioned) ...[
          SizedBox(height: d.isTv ? 10 : 8),
          // The lines of [cardCaptionHeight].
          line(.78, d.type.caption, 1.45),
          line(.42, d.type.caption2, 1.5),
        ],
      ],
    );
  }
}

/// A [MediaRow] that is being read: its heading and its cards.
class WaitingRow extends StatelessWidget {
  const WaitingRow({
    super.key,
    required this.width,
    required this.aspect,
    this.captioned = true,
    this.titled = true,
    this.height,
    this.gap,
    this.top,
    this.bottom,
  });

  /// Of a card.
  final double width;
  final double aspect;
  final bool captioned;
  final bool titled;

  /// Of the cards with the air around them; by default as of a shelf of Home.
  final double? height;
  final double? gap;

  /// Over the cards.
  final double? top;

  /// Before the next row.
  final double? bottom;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final cards =
        width / aspect +
        (captioned
            ? cardCaptionHeight(d, MediaQuery.textScalerOf(context))
            : 0) +
        (d.isTv ? 12 : 6);
    final space = gap ?? d.gap;
    final count = (MediaQuery.sizeOf(context).width / (width + space)).ceil();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (titled)
          Padding(
            padding: EdgeInsets.only(
              left: d.pageInsets.left,
              right: d.pageInsets.right,
              bottom: d.isTv ? 6 : 10,
            ),
            child: WaitingLine(
              width: d.isTv ? 190 : 150,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        SizedBox(
          height: height ?? cards,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            primary: false,
            padding: EdgeInsets.only(
              left: d.pageInsets.left,
              top: top ?? (d.isTv ? 10 : 4),
            ),
            itemCount: count,
            separatorBuilder: (_, _) => SizedBox(width: space),
            itemBuilder: (_, _) => Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: width,
                child: WaitingCard(aspect: aspect, captioned: captioned),
              ),
            ),
          ),
        ),
        SizedBox(height: bottom ?? d.rowGap),
      ],
    );
  }
}

/// Keeps the room of [child] and nothing of it: a button that will stand
/// there is as tall as this one.
class WaitingRoom extends StatelessWidget {
  const WaitingRoom({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    child: ExcludeSemantics(
      child: Visibility(
        visible: false,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: child,
      ),
    ),
  );
}

/// The wall of a page, as a sliver: as many cards as the screen shows, laid
/// out by the [grid] of the wall itself.
class WaitingWall extends StatelessWidget {
  const WaitingWall({
    super.key,
    required this.grid,
    required this.aspect,
    this.captioned = true,
    this.label,
  });

  final SliverGridDelegate grid;
  final double aspect;
  final bool captioned;

  /// What screen readers hear; by default that the library is being read.
  final String? label;

  @override
  Widget build(BuildContext context) => WaitingSliver(
    label: label ?? context.l10n.libraryWaiting,
    child: GridView.builder(
      primary: false,
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: grid,
      // Only those in sight are built.
      itemBuilder: (_, _) => Align(
        alignment: Alignment.topCenter,
        child: WaitingCard(aspect: aspect, captioned: captioned),
      ),
    ),
  );
}

/// [child] in what the screen has left under the slivers before it, cut at
/// its end: a page that waits has nothing to scroll to.
class WaitingSliver extends StatelessWidget {
  const WaitingSliver({super.key, required this.label, required this.child});

  final String? label;
  final Widget child;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, box) => SliverToBoxAdapter(
      child: SizedBox(
        height: math.max(
          240,
          box.viewportMainAxisExtent - box.precedingScrollExtent,
        ),
        child: PaWaiting(label: label, child: child),
      ),
    ),
  );
}

/// [child] from the top of the page as tall as it is, cut where the page
/// ends.
class WaitingPage extends StatelessWidget {
  const WaitingPage({super.key, required this.label, required this.child});

  final String? label;
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: PaWaiting(
      label: label,
      child: SingleChildScrollView(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        child: child,
      ),
    ),
  );
}

/// The words over the picture of a title: its name, its facts, the main
/// button. They stand at the lower edge of [height].
class WaitingWords extends StatelessWidget {
  const WaitingWords({
    super.key,
    required this.height,
    required this.bottom,
    this.button = true,
  });

  final double height;
  final double bottom;
  final bool button;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return SizedBox(
      height: height,
      child: Padding(
        padding: d.pageSides.copyWith(bottom: bottom),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            WaitingShape(
              width: d.isPhone ? 240 : 380,
              height: d.type.display,
              radius: 10,
            ),
            const SizedBox(height: 14),
            WaitingLine(width: d.isPhone ? 190 : 280, style: theme.bodyLarge),
            if (button) ...[const SizedBox(height: 18), const WaitingButton()],
          ],
        ),
      ),
    );
  }
}

/// The main button of a page (`KButton.lens`).
class WaitingButton extends StatelessWidget {
  const WaitingButton({super.key, this.width});

  final double? width;

  @override
  Widget build(BuildContext context) => WaitingShape(
    width: width ?? (KDensity.of(context).isPhone ? 170 : 200),
    height: lensButtonHeight(KDensity.of(context)),
    radius: 999,
  );
}

/// A code that a server is asked for: the large letters, when it has them in
/// this [style], and the square of its QR code under them.
class WaitingQr extends StatelessWidget {
  const WaitingQr({super.key, required this.size, this.style});

  final double size;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Center(
    child: PaWaiting(
      label: context.l10n.commonLoading,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (style case final style?) ...[
            WaitingLine(width: size * 1.3, style: style),
            const SizedBox(height: 18),
          ],
          WaitingShape(width: size, height: size, radius: size * .1),
        ],
      ),
    ),
  );
}

/// The fields of a form (`KField`), each with its name over it.
class WaitingFields extends StatelessWidget {
  const WaitingFields({super.key, this.fields = 2});

  final int fields;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final text = Theme.of(context).textTheme;
    return PaWaiting(
      label: context.l10n.commonLoading,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < fields; i++) ...[
            WaitingLine(width: 110.0 + i % 2 * 40, style: text.titleSmall),
            const SizedBox(height: 7),
            WaitingShape(
              width: double.infinity,
              height: 48,
              radius: d.controlRadius,
            ),
            const SizedBox(height: 18),
          ],
        ],
      ),
    );
  }
}

/// The rows of posters a search will bring.
class WaitingRows extends StatelessWidget {
  const WaitingRows({super.key, this.rows = 2});

  final int rows;

  @override
  Widget build(BuildContext context) => PaWaiting(
    label: context.l10n.searchWaiting,
    child: Column(
      children: [
        for (var r = 0; r < rows; r++)
          WaitingRow(width: KDensity.of(context).posterWidth, aspect: 2 / 3),
      ],
    ),
  );
}
