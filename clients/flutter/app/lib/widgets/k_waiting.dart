// SPDX-License-Identifier: MPL-2.0
//
// Something is on its way, beside words or in the place of a sign
// (DSN-054): the ring of the main button in small, instead of Material's
// spinner. With [progress] it runs that far.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing;

class KWaiting extends StatelessWidget {
  const KWaiting({super.key, this.size = 22, this.progress});

  final double size;

  /// 0..1; null: how long it takes is not known.
  final double? progress;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: PaMoonRing(
      busy: progress == null,
      progress: progress,
      inset: size * .06,
      scale: size / 44,
    ),
  );
}
