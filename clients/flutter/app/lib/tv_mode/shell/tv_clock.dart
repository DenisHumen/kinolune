// SPDX-License-Identifier: MPL-2.0
//
// The clock at the end of the top bar of a TV (DSN-064, tv-mode.md 9): «OK»
// opens the quick menu, where the way out of the TV mode is.

import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../services/app_services.dart';
import '../../theme/kinolune_theme.dart' show KMotion;
import '../../widgets/focusable.dart';
import '../parts/tv_parts.dart';
import '../quick_menu/quick_menu.dart';
import '../tv_root.dart';

class TvClockButton extends StatelessWidget {
  const TvClockButton({super.key});

  @override
  Widget build(BuildContext context) => TvTime(
    now: Services.of(context).clock,
    builder: (context, now) {
      final time = TvTime.format(context, now);
      return KFocusable(
        key: const ValueKey('nav-tv-clock'),
        onActivate: () => toggleTvQuickMenu(TvRoot.maybeOf(context)),
        radius: 999,
        light: false,
        focusScale: 1.06,
        semanticLabel: '${context.l10n.tvQuickMenu}, $time',
        builder: (context, focused) => ExcludeSemantics(
          child: AnimatedContainer(
            duration: KMotion.focus,
            height: tvPx(60),
            padding: EdgeInsets.symmetric(horizontal: tvPx(26)),
            decoration: BoxDecoration(
              color: focused ? TvColours.focus : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Center(
              widthFactor: 1,
              child: Text(
                time,
                style: TextStyle(
                  fontSize: tvPx(29),
                  fontWeight: FontWeight.w500,
                  color: TvMatte.ink(focused: focused),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
