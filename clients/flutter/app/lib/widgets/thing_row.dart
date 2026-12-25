// SPDX-License-Identifier: MPL-2.0
//
// One row for one thing (DSN-054): a source, a folder, a file on its way
// up or down, a kind to add. A picture or a sign, the name, its state in
// words, and what can be done with it. The same row everywhere, so that the
// pages of files read as one: what is on its way has the ring on its
// picture, what is done has none.
//
// - [ThingRow]: the row. On a TV the row under the remote is a white plate,
//   as in Settings and in menus; its round actions stand beside it.
// - [ThingPicture]: the picture or the sign with the ring.
// - [RowButton]: a round quiet action at the end of a row or in a header.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;
import 'package:pa_haptics/pa_haptics.dart';

import '../theme/kinolune_theme.dart';
import 'artwork.dart';
import 'focusable.dart';
import 'tv_form_focus.dart';

/// The ink of what stands in a [ThingRow]: dark on the white plate of a TV,
/// null elsewhere.
class RowInk extends InheritedWidget {
  const RowInk({super.key, required this.color, required super.child});

  final Color? color;

  static Color? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RowInk>()?.color;

  @override
  bool updateShouldNotify(RowInk old) => old.color != color;
}

class ThingRow extends StatelessWidget {
  const ThingRow({
    super.key,
    required this.title,
    this.picture,
    this.detail,
    this.detailKey,
    this.detailLines = 2,
    this.below,
    this.facts = const [],
    this.trailing,
    this.actions = const [],
    this.onTap,
    this.onMenu,
    this.autofocus = false,
    this.focusNode,
    this.selected,
    this.toggled,
    this.enabled = true,
    this.lit = false,
    this.haptic = HapticEvent.tap,
    this.semanticLabel,
    this.titleStyle,
    this.pictureTop = false,
  });

  final String title;

  /// A [ThingPicture], or a small sign.
  final Widget? picture;

  /// The state in words, under the name.
  final String? detail;
  final Key? detailKey;
  final int detailLines;

  /// Under the words, as wide as they are.
  final Widget? below;

  /// Short facts in columns at the end (size, date) in a wide window.
  final List<({String text, double width})> facts;

  /// Inside the row, before the actions: a tick, a chevron, a switch.
  final Widget? trailing;

  /// Beside the row: [RowButton]s, stops of their own for the remote.
  final List<Widget> actions;
  final VoidCallback? onTap;

  /// Right click, long press, the menu key or a held OK.
  final ValueChanged<Offset>? onMenu;
  final bool autofocus;
  final FocusNode? focusNode;

  /// One of several to choose from; null: it is not.
  final bool? selected;

  /// On or off of a switch; null: it is none.
  final bool? toggled;
  final bool enabled;

  /// Something is held over it (a file being dragged).
  final bool lit;
  final HapticEvent? haptic;
  final String? semanticLabel;
  final TextStyle? titleStyle;

  /// The picture stands at the first line of long words.
  final bool pictureTop;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    // Large text gets its lines instead of an early end.
    final large = MediaQuery.textScalerOf(context).scale(10) > 13;
    final row = Semantics(
      selected: selected,
      enabled: enabled,
      inMutuallyExclusiveGroup: selected != null,
      child: KFocusable(
        onActivate: enabled ? onTap : null,
        onContextMenu: enabled ? onMenu : null,
        focusable: enabled && (onTap != null || onMenu != null),
        autofocus: autofocus && enabled,
        focusNode: focusNode,
        focusScale: 1,
        light: false,
        shadow: false,
        frame: !d.isTv,
        radius: d.controlRadius,
        toggled: toggled,
        haptic: haptic,
        semanticLabel: semanticLabel ?? title,
        builder: (context, active) {
          final plate = active && d.isTv;
          final ink = plate ? KColors.focusLabel : null;
          final quiet = ink ?? KColors.textSecondary;
          return AnimatedContainer(
            duration: PaMotion.of(context).duration(KMotion.focus),
            constraints: BoxConstraints(minHeight: d.isPhone ? 56 : 48),
            padding: EdgeInsets.symmetric(
              horizontal: d.isTv ? 14 : 12,
              vertical: d.isTv ? 7 : 9,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(d.controlRadius),
              color: plate
                  ? KColors.focusFill
                  : lit
                  ? KColors.overlay(.2)
                  : active && (onTap != null || onMenu != null)
                  ? KColors.overlay(.09)
                  : KColors.overlay(0),
            ),
            child: Opacity(
              opacity: enabled ? 1 : .42,
              child: RowInk(
                color: ink,
                child: IconTheme.merge(
                  data: IconThemeData(color: quiet, size: d.isTv ? 26 : 24),
                  child: Row(
                    crossAxisAlignment: pictureTop
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.center,
                    children: [
                      if (picture case final p?) ...[
                        p,
                        SizedBox(width: d.isTv ? 16 : 14),
                      ],
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ExcludeSemantics(
                              child: Text(
                                title,
                                maxLines: large ? 5 : 2,
                                overflow: TextOverflow.ellipsis,
                                style: (titleStyle ?? theme.titleMedium)
                                    ?.copyWith(color: ink),
                              ),
                            ),
                            if (detail case final words? when words.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  words,
                                  key: detailKey,
                                  maxLines: large
                                      ? detailLines + 4
                                      : detailLines,
                                  overflow: TextOverflow.ellipsis,
                                  style: rowDetailStyle(context)
                                      ?.copyWith(color: quiet),
                                ),
                              ),
                            ?below,
                          ],
                        ),
                      ),
                      for (final f in facts) ...[
                        const SizedBox(width: 16),
                        SizedBox(
                          width:
                              f.width *
                              MediaQuery.textScalerOf(context).scale(10) /
                              10,
                          child: Text(
                            f.text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.end,
                            style: rowDetailStyle(context)?.copyWith(
                              color: quiet,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                      if (trailing case final t?) ...[
                        const SizedBox(width: 12),
                        t,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
    if (actions.isEmpty) return row;
    return Row(
      children: [
        Expanded(child: row),
        for (final a in actions) ...[SizedBox(width: d.isTv ? 10 : 4), a],
        // The whole target of a finger (48) stays inside the list.
        if (d.isPhone) const SizedBox(width: 3),
      ],
    );
  }
}

/// The second line of a row: a step up from the captions, so that states
/// are read from the sofa too.
TextStyle? rowDetailStyle(BuildContext context) {
  final d = KDensity.of(context);
  return Theme.of(context).textTheme.bodySmall?.copyWith(
    fontSize: d.isTv ? 13.5 : (d.isPhone ? 13 : 12.5),
    height: 1.3,
    color: KColors.textSecondary,
  );
}

/// The chevron of a row that opens something.
class RowChevron extends StatelessWidget {
  const RowChevron({super.key});

  @override
  Widget build(BuildContext context) => Icon(
    Icons.chevron_right_rounded,
    color: RowInk.of(context) ?? KColors.textTertiary,
  );
}

/// The tick of the chosen row of several; the others keep its room.
class RowTick extends StatelessWidget {
  const RowTick({super.key, required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 24,
    child: on
        ? Icon(
            Icons.check_rounded,
            color: RowInk.of(context) ?? KColors.textPrimary,
          )
        : null,
  );
}

/// The picture of a thing: its still or poster, or a sign on a quiet disc.
/// While something happens to it the picture steps back and the ring stands
/// on it; when it is done the ring is gone and the picture is bright again.
class ThingPicture extends StatelessWidget {
  const ThingPicture({
    super.key,
    this.icon,
    this.sign,
    this.url,
    this.seed = '',
    this.aspect = 1,
    this.progress,
    this.busy = false,
    this.waiting = false,
    this.dim = false,
    this.tone,
    this.size,
  });

  /// The sign: on the disc without a picture, in the ring with one.
  final IconData? icon;

  /// Drawn instead of [icon] on the disc (the glyph of a kind of source).
  final Widget? sign;

  /// The picture; null or empty: the sign alone.
  final String? url;
  final String seed;

  /// Width to height of the picture.
  final double aspect;

  /// 0..1: the ring runs that far.
  final double? progress;

  /// On its way, how far is not known.
  final bool busy;

  /// Its turn has not come: the sign, no ring.
  final bool waiting;

  /// Stepped back without a ring (watched, gone).
  final bool dim;

  /// Colour of the sign where the state has one (something failed).
  final Color? tone;

  /// Height; by default that of the rows of the device.
  final double? size;

  static double heightOf(BuildContext context) {
    final d = KDensity.of(context);
    return d.isTv ? 46 : (d.isPhone ? 48 : 44);
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final h = size ?? heightOf(context);
    final ring = busy || progress != null;
    final ink = RowInk.of(context);
    Widget lens(double side, {required bool onPicture}) {
      final black = ring || onPicture;
      final glyph = IconTheme.merge(
        data: IconThemeData(
          size: side * (ring ? .46 : .5),
          color: tone ?? (black ? KColors.onArt : ink ?? KColors.textPrimary),
        ),
        child: sign ?? Icon(icon),
      );
      return SizedBox.square(
        dimension: side,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: black
                ? KColors.lens
                : ink == null
                ? KColors.overlay(.09)
                : ink.withValues(alpha: .1),
          ),
          child: ring
              ? PaMoonRing(
                  busy: busy && progress == null,
                  progress: progress,
                  inset: side * .07,
                  scale: side / 44,
                  child: Center(child: glyph),
                )
              : Center(child: glyph),
        ),
      );
    }

    final u = url;
    if (u == null || u.isEmpty) return lens(h, onPicture: false);
    final back = ring || waiting || dim || tone != null;
    return SizedBox(
      width: h * aspect,
      height: h,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(d.cardRadius * .5),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: KColors.bgBase,
              child: AnimatedOpacity(
                opacity: back ? .45 : 1,
                duration: PaMotion.of(context).duration(KMotion.crossfadeArt),
                child: Artwork(
                  url: u,
                  seed: seed,
                  style: aspect > 1
                      ? ArtStyle.backdrop
                      : aspect < 1
                      ? ArtStyle.poster
                      : ArtStyle.album,
                ),
              ),
            ),
            if (ring || waiting || tone != null)
              Center(
                child: lens(h * (aspect < 1 ? .54 : .68), onPicture: true),
              ),
          ],
        ),
      ),
    );
  }
}

/// A round quiet action: at the end of a row, in a header.
class RowButton extends StatelessWidget {
  const RowButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.autofocus = false,
    this.focusNode,
    this.destructive = false,
    this.filled = false,
  });

  final IconData icon;

  /// Its tooltip and its name for screen readers.
  final String label;
  final VoidCallback? onPressed;
  final bool autofocus;
  final FocusNode? focusNode;

  /// Takes something away for good.
  final bool destructive;

  /// Has a body at rest too (in a header, where nothing holds it).
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final side = d.isPhone ? 44.0 : 40.0;
    final on = onPressed != null;
    return TvFocusPlace(
      TvFocusRank.aside,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Semantics(
          enabled: on,
          child: KFocusable(
            autofocus: autofocus,
            focusNode: focusNode,
            focusable: on,
            onActivate: onPressed,
            focusScale: d.focusScaleButton,
            radius: 999,
            light: false,
            semanticLabel: label,
            builder: (context, active) {
              final white = active && on && d.isTv;
              return AnimatedContainer(
                duration: PaMotion.of(context).duration(KMotion.focus),
                width: side,
                height: side,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: white
                      ? KColors.focusFill
                      : active && on
                      ? KColors.overlay(.16)
                      : KColors.overlay(filled ? .09 : 0),
                ),
                child: Icon(
                  icon,
                  size: 22,
                  color:
                      (white
                              ? destructive
                                    ? KColors.focusProblem
                                    : KColors.focusLabel
                              : destructive
                              ? KColors.statusProblem
                              : KColors.textPrimary)
                          .withValues(alpha: on ? 1 : .35),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The heading over a group of rows, with a quiet count and an action.
class RowsHeading extends StatelessWidget {
  const RowsHeading(this.text, {super.key, this.count, this.trailing});

  final String text;
  final String? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final words = Wrap(
      spacing: 10,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Semantics(header: true, child: Text(text, style: theme.titleLarge)),
        if (count case final c?) Text(c, style: rowDetailStyle(context)),
      ],
    );
    final action = trailing;
    return Padding(
      padding: EdgeInsets.fromLTRB(12, d.isTv ? 14 : 20, 12, 8),
      // Large text: the action takes a line of its own.
      child:
          action != null &&
              d.isCompact(context) &&
              MediaQuery.textScalerOf(context).scale(10) > 13
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [words, const SizedBox(height: 10), action],
            )
          : Row(
              children: [
                Expanded(child: words),
                if (action != null) ...[const SizedBox(width: 12), action],
              ],
            ),
    );
  }
}
