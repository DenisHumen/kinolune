// SPDX-License-Identifier: MPL-2.0
//
// The background of every page in redesign v2 (DSN-030, docs/design/
// palette-v2.md «Требование 3»): the palette background with a near-
// invisible drifting ambient light (PaAmbientLight, DSN-012) of the accent
// and the second accent, like lamp light on a concrete wall. The page
// transition (KPageTransitionsBuilder) puts one under every page route, so
// scaffolds are transparent and nothing has to remember to draw it.
//
// A detail page tints its light from the artwork with [KBackdropTint]
// (e.g. `PaArtAccent` / `PaAccent.muted` of the poster's dominant colour).
//
// Each page is also one card group (PaCardGroupScope, DSN-026): while a
// card shows its preview, the other cards of the page grey out.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import 'kinolune_theme.dart';

/// The palette background with the ambient light behind [child].
class KBackdrop extends StatefulWidget {
  const KBackdrop({super.key, required this.child});

  final Widget child;

  /// Peak opacity of the light (palette-v2: 6–12 %).
  static const intensity = .08;

  @override
  State<KBackdrop> createState() => _KBackdropState();
}

class _KBackdropState extends State<KBackdrop> {
  final _tint = ValueNotifier<Color?>(null);
  final _group = PaCardGroup();

  @override
  void dispose() {
    _tint.dispose();
    _group.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: KColors.bgBase,
      child: _TintScope(
        tint: _tint,
        child: ValueListenableBuilder<Color?>(
          valueListenable: _tint,
          child: PaCardGroupScope(group: _group, child: widget.child),
          builder: (context, tint, child) => PaAmbientLight(
            colour: tint ?? KColors.accent,
            secondary: tint == null ? KColors.accentSoft : KColors.accent,
            intensity: KBackdrop.intensity,
            child: child,
          ),
        ),
      ),
    );
  }
}

class _TintScope extends InheritedWidget {
  const _TintScope({required this.tint, required super.child});

  final ValueNotifier<Color?> tint;

  @override
  bool updateShouldNotify(_TintScope old) => tint != old.tint;
}

/// Tints the ambient light of the page around it with [colour] (a muted
/// artwork colour) while it is in the tree; null keeps the palette light.
class KBackdropTint extends StatefulWidget {
  const KBackdropTint({super.key, required this.colour, required this.child});

  final Color? colour;
  final Widget child;

  @override
  State<KBackdropTint> createState() => _KBackdropTintState();
}

class _KBackdropTintState extends State<KBackdropTint> {
  ValueNotifier<Color?>? _target;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final t = context.getInheritedWidgetOfExactType<_TintScope>()?.tint;
    if (!identical(t, _target)) {
      _set(null);
      _target = t;
      _set(widget.colour);
    }
  }

  @override
  void didUpdateWidget(KBackdropTint old) {
    super.didUpdateWidget(old);
    if (old.colour != widget.colour) _set(widget.colour);
  }

  /// Changes the light after the frame: the backdrop is an ancestor.
  void _set(Color? c) {
    final target = _target;
    if (target == null || target.value == c) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (target.value != c) target.value = c;
    });
  }

  @override
  void dispose() {
    final target = _target;
    if (target != null && target.value == widget.colour) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // The backdrop may already be gone with its page.
        try {
          target.value = null;
        } on FlutterError {
          // Disposed.
        }
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
