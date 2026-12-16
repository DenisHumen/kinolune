// SPDX-License-Identifier: MPL-2.0
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

/// The slider of the app: the parameters and the look of Material's.
///
/// BUG-146: Material's `Slider` always keeps an overlay for its value
/// bubble. The semantics node of that overlay has no parent in the tree that
/// Flutter sends to Windows, and Windows then refuses the whole update: a
/// page with a slider did not exist for Narrator. This one has no overlay.
///
/// Colours come from the ambient [SliderTheme]. Left and Right change the
/// value while it has focus; Up and Down leave it, as on a TV.
class KSlider extends StatefulWidget {
  const KSlider({
    super.key,
    required this.value,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.semanticLabel,
    this.semanticFormatterCallback,
    required this.onChanged,
    this.onChangeEnd,
    this.pill = false,
  });

  /// The thumb of the player bar's lines (DSN-047): a pill.
  final bool pill;

  final double value;
  final double min;
  final double max;

  /// Steps between [min] and [max]; null: any value.
  final int? divisions;
  final String? semanticLabel;

  /// The value as a screen reader says it; default: percent.
  final String Function(double value)? semanticFormatterCallback;

  /// Null: disabled.
  final ValueChanged<double>? onChanged;

  /// The value a drag, a tap or a key ended with.
  final ValueChanged<double>? onChangeEnd;

  @override
  State<KSlider> createState() => _KSliderState();
}

class _KSliderState extends State<KSlider> {
  static const _height = 48.0;
  static const _thumb = 10.0;

  final _focus = FocusNode(debugLabel: 'KSlider');
  bool _focused = false;
  bool _hovered = false;

  /// The last value of the drag in progress.
  double? _drag;

  bool get _enabled => widget.onChanged != null && widget.max > widget.min;

  /// One key press: a division, else 5 %, as Material's.
  double get _step =>
      (widget.max - widget.min) /
      (widget.divisions != null ? widget.divisions! : 20);

  double _snap(double v) {
    final n = widget.divisions;
    final c = v.clamp(widget.min, widget.max).toDouble();
    if (n == null || widget.max <= widget.min) return c;
    final span = widget.max - widget.min;
    return widget.min + ((c - widget.min) / span * n).round() / n * span;
  }

  double _share(double v) => widget.max <= widget.min
      ? 0
      : ((v - widget.min) / (widget.max - widget.min)).clamp(0.0, 1.0);

  double _valueAt(double dx, double width) {
    final track = math.max(1.0, width - 2 * _thumb);
    var share = ((dx - _thumb) / track).clamp(0.0, 1.0);
    if (Directionality.of(context) == TextDirection.rtl) share = 1 - share;
    return _snap(widget.min + share * (widget.max - widget.min));
  }

  void _moveBy(double delta) {
    if (!_enabled) return;
    final v = _snap(widget.value + delta);
    if (v == widget.value) return;
    widget.onChanged!(v);
    widget.onChangeEnd?.call(v);
  }

  void _dragTo(double dx, double width) {
    final v = _valueAt(dx, width);
    if (v == _drag) return;
    _drag = v;
    widget.onChanged!(v);
  }

  void _dragEnd() {
    final v = _drag;
    _drag = null;
    if (v != null) widget.onChangeEnd?.call(v);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (!_enabled || e is KeyUpEvent) return KeyEventResult.ignored;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      _moveBy(ltr ? _step : -_step);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _moveBy(ltr ? -_step : _step);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = SliderTheme.of(context);
    final scheme = Theme.of(context).colorScheme;
    final active = theme.activeTrackColor ?? scheme.primary;
    final format =
        widget.semanticFormatterCallback ??
        (double v) => '${(_share(v) * 100).round()} %';
    final up = _snap(widget.value + _step);
    final down = _snap(widget.value - _step);
    return Semantics(
      container: true,
      slider: true,
      enabled: _enabled,
      focusable: _enabled,
      focused: _focused,
      label: widget.semanticLabel,
      value: format(widget.value),
      increasedValue: _enabled ? format(up) : null,
      decreasedValue: _enabled ? format(down) : null,
      onIncrease: _enabled ? () => _moveBy(_step) : null,
      onDecrease: _enabled ? () => _moveBy(-_step) : null,
      child: Focus(
        focusNode: _focus,
        canRequestFocus: _enabled,
        includeSemantics: false,
        onFocusChange: (f) => setState(() => _focused = f),
        onKeyEvent: _onKey,
        child: MouseRegion(
          cursor: _enabled ? SystemMouseCursors.click : MouseCursor.defer,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: LayoutBuilder(
            builder: (context, c) {
              final width = c.maxWidth.isFinite ? c.maxWidth : 200.0;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTapUp: !_enabled
                    ? null
                    : (d) {
                        _focus.requestFocus();
                        _dragTo(d.localPosition.dx, width);
                        _dragEnd();
                      },
                onHorizontalDragStart: !_enabled
                    ? null
                    : (d) => _dragTo(d.localPosition.dx, width),
                onHorizontalDragUpdate: !_enabled
                    ? null
                    : (d) => _dragTo(d.localPosition.dx, width),
                onHorizontalDragEnd: !_enabled ? null : (_) => _dragEnd(),
                onHorizontalDragCancel: !_enabled ? null : _dragEnd,
                child: CustomPaint(
                  size: Size(width, _height),
                  painter: _SliderPainter(
                    share: _share(widget.value),
                    ltr: Directionality.of(context) == TextDirection.ltr,
                    trackHeight: theme.trackHeight ?? 4,
                    thumb: _thumb,
                    pill: widget.pill,
                    active: _enabled
                        ? active
                        : scheme.onSurface.withValues(alpha: .38),
                    inactive:
                        theme.inactiveTrackColor ??
                        KColors.textPrimary.withValues(alpha: .16),
                    thumbColor: _enabled
                        ? theme.thumbColor ?? active
                        : scheme.onSurface.withValues(alpha: .38),
                    halo: _enabled && (_focused || _hovered)
                        ? theme.overlayColor ?? active.withValues(alpha: .16)
                        : null,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SliderPainter extends CustomPainter {
  const _SliderPainter({
    required this.share,
    required this.ltr,
    required this.trackHeight,
    required this.thumb,
    required this.pill,
    required this.active,
    required this.inactive,
    required this.thumbColor,
    required this.halo,
  });

  final double share;
  final bool ltr;
  final double trackHeight;
  final double thumb;
  final bool pill;
  final Color active;
  final Color inactive;
  final Color thumbColor;

  /// The circle around the thumb under the pointer or with focus.
  final Color? halo;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final left = thumb;
    final right = math.max(left, size.width - thumb);
    final x = ltr
        ? left + (right - left) * share
        : right - (right - left) * share;
    void track(double from, double to, Color color) => canvas.drawRRect(
      RRect.fromLTRBR(
        from,
        y - trackHeight / 2,
        to,
        y + trackHeight / 2,
        Radius.circular(trackHeight / 2),
      ),
      Paint()..color = color,
    );
    track(left, right, inactive);
    ltr ? track(left, x, active) : track(x, right, active);
    if (halo != null) {
      canvas.drawCircle(Offset(x, y), thumb * 2, Paint()..color = halo!);
    }
    final paint = Paint()..color = thumbColor;
    if (pill) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, y), width: 20, height: 15),
          const Radius.circular(7.5),
        ),
        paint,
      );
    } else {
      canvas.drawCircle(Offset(x, y), thumb, paint);
    }
  }

  @override
  bool shouldRepaint(_SliderPainter old) =>
      old.share != share ||
      old.ltr != ltr ||
      old.trackHeight != trackHeight ||
      old.pill != pill ||
      old.active != active ||
      old.inactive != inactive ||
      old.thumbColor != thumbColor ||
      old.halo != halo;
}
