// SPDX-License-Identifier: MPL-2.0
//
// The switch of the settings (DSN-053): the main button in small. On, it is
// the light capsule with the dark lens in it; off, an empty dark one. While
// a finger or the pointer is on it the lens swells and the light comes to
// its edge, as controls of glass do when they are touched. Built on
// Material's Switch, so dragging, keys and screen readers stay the same.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMotion, PaSpectralEdge;

import '../theme/kinolune_theme.dart';

class KSwitch extends StatefulWidget {
  const KSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.onPlaque = false,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  /// Stands on the light plaque of the remote's focus: what is light on the
  /// glass cannot be seen there, so dark and light change places.
  final bool onPlaque;

  static const size = Size(52, 32);

  @override
  State<KSwitch> createState() => _KSwitchState();
}

class _KSwitchState extends State<KSwitch> {
  bool _hot = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.value;
    final works = widget.onChanged != null;
    final motion = PaMotion.of(context);
    final hot = _hot && works;
    final lens = hot ? 27.0 : 24.0;
    final (track, thumb, empty) = widget.onPlaque
        ? (KColors.focusLabel, KColors.focusFill, KColors.focusLabel)
        : (KColors.accent, KColors.lens, KColors.textSecondary);
    final outline = widget.onPlaque ? KColors.focusLabel : KColors.textTertiary;
    return MouseRegion(
      onEnter: (_) => setState(() => _hot = true),
      onExit: (_) => setState(() => _hot = false),
      child: Listener(
        onPointerDown: (_) => setState(() => _hot = true),
        onPointerUp: (_) => setState(() => _hot = false),
        onPointerCancel: (_) => setState(() => _hot = false),
        child: SizedBox.fromSize(
          size: KSwitch.size,
          // One that cannot be used steps back and does not answer.
          child: Opacity(
            opacity: works ? 1 : .38,
            alwaysIncludeSemantics: true,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // Drawn by us, worked by Material: the switch itself is clear.
                AnimatedContainer(
                  duration: motion.fast,
                  decoration: BoxDecoration(
                    color: on
                        ? track
                        : KColors.overlay(widget.onPlaque ? 0 : .08),
                    borderRadius: BorderRadius.circular(999),
                    // WCAG 1.4.11: the empty switch is seen by its outline.
                    border: Border.all(color: on ? track : outline, width: 1.5),
                  ),
                ),
                AnimatedAlign(
                  duration: motion.normal,
                  curve: Curves.easeOutBack,
                  alignment: on
                      ? AlignmentDirectional.centerEnd
                      : AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: (32 - lens) / 2),
                    child: AnimatedContainer(
                      duration: motion.fast,
                      width: lens,
                      height: lens,
                      decoration: BoxDecoration(
                        color: on ? thumb : empty,
                        shape: BoxShape.circle,
                      ),
                      child: PaSpectralEdge(
                        radius: 99,
                        light: hot ? PaEdgeLight.lit : PaEdgeLight.quiet,
                        visible: on,
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
                Opacity(
                  opacity: 0,
                  alwaysIncludeSemantics: true,
                  child: Switch.adaptive(
                    value: on,
                    onChanged: widget.onChanged,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
