// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:pa_design/pa_design.dart' show PaGlass, PaGlassLevel, PaMotion;

import '../l10n/pa_player_strings.dart';
import '../ui/focus_button.dart';
import '../ui/min_tap_target.dart';
import '../ui/player_glyphs.dart';
import '../ui/tokens.dart';
import 'player_bar_strings.dart';

/// How the player bar is laid out (DSN-047).
enum PlayerBarLayout {
  /// A computer: volume left, transport in the middle, the rest right.
  desktop,

  /// A tablet or a phone on its side: the same bar without the volume,
  /// which has keys of its own on the device.
  touch,

  /// A phone upright: one row for the thumb; the rarely used buttons move
  /// to the top of the screen.
  phone,

  /// A TV: the touch bar, read and aimed at from the sofa.
  tv;

  /// The layout for a window of [size].
  static PlayerBarLayout of(
    Size size, {
    required bool tv,
    required bool desktop,
  }) {
    if (tv) return PlayerBarLayout.tv;
    // BUG-274: a computer has up to five buttons on the right (subtitles,
    // settings, mini window, full screen, chapters); below these widths they
    // do not fit beside the middle.
    if (size.width < (desktop ? 608 : 600)) return PlayerBarLayout.phone;
    return desktop && size.width >= 800
        ? PlayerBarLayout.desktop
        : PlayerBarLayout.touch;
  }

  /// Everything on the bar grows with it.
  double get scale => this == PlayerBarLayout.tv ? 1.3 : 1;

  double get maxWidth => switch (this) {
    PlayerBarLayout.desktop => 900,
    PlayerBarLayout.touch => 820,
    PlayerBarLayout.phone => 560,
    PlayerBarLayout.tv => 1240,
  };

  /// Space around the bar: it floats over the picture.
  EdgeInsets margin(Size size) => switch (this) {
    PlayerBarLayout.phone => const EdgeInsets.fromLTRB(12, 0, 12, 12),
    PlayerBarLayout.touch => EdgeInsets.fromLTRB(
      24,
      0,
      24,
      size.height < 480 ? 10 : 28,
    ),
    PlayerBarLayout.desktop => const EdgeInsets.fromLTRB(24, 0, 24, 28),
    PlayerBarLayout.tv => const EdgeInsets.fromLTRB(96, 0, 96, 54),
  };

  EdgeInsets get padding => switch (this) {
    PlayerBarLayout.phone => const EdgeInsets.fromLTRB(8, 8, 8, 2),
    PlayerBarLayout.tv => const EdgeInsets.fromLTRB(28, 16, 28, 12),
    _ => const EdgeInsets.fromLTRB(16, 8, 16, 4),
  };

  double get radius => this == PlayerBarLayout.tv ? 34 : 26;
}

/// The material of the bar: nearly black in the palette's deepest tone, so
/// white signs read on any picture, over glass where the device has it.
class PlayerBarSurface extends StatelessWidget {
  const PlayerBarSurface({super.key, required this.radius});

  final double radius;

  @override
  Widget build(BuildContext context) {
    final shape = BorderRadius.circular(radius);
    return Stack(
      fit: StackFit.expand,
      children: [
        PaGlass(level: PaGlassLevel.thin, borderRadius: shape),
        DecoratedBox(
          decoration: BoxDecoration(
            color: PaTokens.sunken.withValues(alpha: .72),
            borderRadius: shape,
            border: Border.all(color: PaTokens.text.withValues(alpha: .1)),
          ),
        ),
      ],
    );
  }
}

/// The bar's own parts, put in place by [layout]. The screen gives the
/// buttons; a null one is not there.
class PlayerBarRow extends StatelessWidget {
  const PlayerBarRow({
    super.key,
    required this.layout,
    required this.transport,
    this.volume,
    this.leading = const [],
    this.trailing = const [],
  });

  final PlayerBarLayout layout;

  /// Previous, back, play, forward, next.
  final List<Widget> transport;
  final Widget? volume;
  final List<Widget> leading;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    if (layout == PlayerBarLayout.phone) {
      return Row(
        key: const ValueKey('osd-transport'),
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [...leading, ...transport, ...trailing],
      );
    }
    final gap = SizedBox(width: 4 * layout.scale);
    List<Widget> spaced(List<Widget> list) => [
      for (final (i, w) in list.indexed) ...[if (i > 0) gap, w],
    ];
    // Both sides take the same width, so play stands in the middle of the
    // bar whatever is left and right of it. A side with more buttons than
    // fit (TV mode with large text) gets smaller ones.
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [?volume, ...spaced(leading)],
              ),
            ),
          ),
        ),
        Row(
          key: const ValueKey('osd-transport'),
          mainAxisSize: MainAxisSize.min,
          children: spaced(transport),
        ),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: spaced(trailing),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// One of the transport buttons, in the sizes of the bar.
FocusIconButton transportButton(
  PlayerBarLayout layout,
  PlayerGlyph glyph, {
  Key? key,
  required String tooltip,
  required VoidCallback? onPressed,
  String? label,
  FocusNode? focusNode,
}) {
  final main = glyph == PlayerGlyph.play || glyph == PlayerGlyph.pause;
  final skip = glyph == PlayerGlyph.back || glyph == PlayerGlyph.forward;
  return FocusIconButton(
    key: key,
    glyph: glyph,
    glyphLabel: label,
    tooltip: tooltip,
    onPressed: onPressed,
    focusNode: focusNode,
    size: (main ? 56 : 48) * layout.scale,
    iconSize: (main ? 36 : (skip ? 30 : 23)) * layout.scale,
  );
}

/// One of the quieter buttons at the sides of the bar.
FocusIconButton sideButton(
  PlayerBarLayout layout, {
  Key? key,
  IconData? icon,
  PlayerGlyph? glyph,
  required String tooltip,
  required VoidCallback? onPressed,
  bool active = false,
}) => FocusIconButton(
  key: key,
  icon: icon,
  glyph: glyph,
  tooltip: tooltip,
  onPressed: onPressed,
  active: active,
  size: 44 * layout.scale,
  iconSize: 24 * layout.scale,
);

/// Volume on the bar of a computer: the speaker mutes, the line sets.
class PlayerVolume extends StatefulWidget {
  const PlayerVolume({
    super.key,
    required this.volume,
    required this.onChanged,
    required this.onMute,
  });

  /// 0..100.
  final double volume;
  final ValueChanged<double> onChanged;
  final VoidCallback onMute;

  @override
  State<PlayerVolume> createState() => _PlayerVolumeState();
}

class _PlayerVolumeState extends State<PlayerVolume> {
  bool _hot = false;

  static const _width = 104.0;
  static const _knob = Size(20, 14);

  void _set(Offset local) => widget.onChanged(
    ((local.dx - _knob.width / 2) / (_width - _knob.width)).clamp(0.0, 1.0) *
        100,
  );

  void _step(double by) =>
      widget.onChanged((widget.volume + by).clamp(0.0, 100.0));

  @override
  Widget build(BuildContext context) {
    final l = PlayerBarStrings.of(context);
    final value = (widget.volume / 100).clamp(0.0, 1.0);
    final motion = PaMotion.of(context);
    return Row(
      key: const ValueKey('osd-volume'),
      mainAxisSize: MainAxisSize.min,
      children: [
        FocusIconButton(
          key: const ValueKey('osd-mute'),
          icon: value == 0
              ? Icons.volume_off_rounded
              : value < .5
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded,
          tooltip: value == 0 ? l.unmute : l.mute,
          size: 44,
          iconSize: 24,
          onPressed: widget.onMute,
        ),
        Semantics(
          // BUG-211: its own node, or the title of the film joins the label.
          container: true,
          slider: true,
          label: PaPlayerStrings.of(context).volume,
          value: '${(value * 100).round()} %',
          increasedValue: '${(value * 100 + 5).clamp(0, 100).round()} %',
          decreasedValue: '${(value * 100 - 5).clamp(0, 100).round()} %',
          onIncrease: () => _step(5),
          onDecrease: () => _step(-5),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hot = true),
            onExit: (_) => setState(() => _hot = false),
            child: MinTapTarget(
              child: GestureDetector(
                key: const ValueKey('osd-volume-line'),
                behavior: HitTestBehavior.opaque,
                // The slider above speaks for it.
                excludeFromSemantics: true,
                onTapDown: (d) => _set(d.localPosition),
                onHorizontalDragUpdate: (d) => _set(d.localPosition),
                child: SizedBox(
                  width: _width,
                  height: 28,
                  child: Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      _line(_width, PaTokens.track),
                      _line(
                        _knob.width / 2 + (_width - _knob.width) * value,
                        PaTokens.text,
                      ),
                      Positioned(
                        left: (_width - _knob.width) * value,
                        child: AnimatedScale(
                          scale: _hot ? 1 : .84,
                          duration: motion.instant,
                          child: Container(
                            width: _knob.width,
                            height: _knob.height,
                            decoration: BoxDecoration(
                              color: PaTokens.text,
                              borderRadius: BorderRadius.circular(_knob.height),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _line(double width, Color color) => Container(
    width: width,
    height: 5,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(5),
    ),
  );
}

/// Tells the height of the bar with the space under it, so that what stands
/// over the picture stands above the bar: its height depends on the layout
/// and on the text size (BUG-288).
class PlayerBarHeight extends SingleChildRenderObjectWidget {
  const PlayerBarHeight({super.key, required this.height, super.child});

  final ValueNotifier<double?> height;

  @override
  RenderPlayerBarHeight createRenderObject(BuildContext context) =>
      RenderPlayerBarHeight(height);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderPlayerBarHeight renderObject,
  ) => renderObject.height = height;
}

class RenderPlayerBarHeight extends RenderProxyBox {
  RenderPlayerBarHeight(this.height);

  ValueNotifier<double?> height;

  @override
  void performLayout() {
    super.performLayout();
    final now = size.height;
    if (now == height.value) return;
    // Its listeners build: not during layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) height.value = now;
    });
  }
}
