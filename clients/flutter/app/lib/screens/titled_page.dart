// SPDX-License-Identifier: MPL-2.0
//
// A page of titles without a picture of its own, opened from another: every
// episode of a season, a genre, all results of a search (DSN-054). «Back» is
// the same round glass as on the page it came from and stands in the same
// place: in the floating bar where there is one, in the corner on a phone.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../shell/glass_nav_bar.dart' show BarBack, WantsBarBack;
import '../theme/kinolune_theme.dart';
import '../widgets/page_bar.dart';
import 'detail_sections.dart' show GlassBackButton;

class TitledPage extends StatefulWidget {
  const TitledPage({super.key, required this.title, required this.body});

  final String title;
  final Widget body;

  @override
  State<TitledPage> createState() => _TitledPageState();
}

class _TitledPageState extends State<TitledPage> with WantsBarBack {
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.transparent,
    appBar: _bar(context),
    body: widget.body,
  );

  PreferredSizeWidget _bar(BuildContext context) {
    final d = KDensity.of(context);
    // A remote has its own way back; the button of a TV stays as it is.
    if (d.isTv) return kLargeTitleBar(context, widget.title);
    final inBar = BarBack.maybeOf(context) != null;
    final back =
        !inBar && (ModalRoute.of(context)?.impliesAppBarDismissal ?? false);
    return AppBar(
      toolbarHeight: 76,
      automaticallyImplyLeading: false,
      leadingWidth: back ? d.pageInsets.left - 8 + 48 : null,
      leading: back
          ? Align(
              alignment: AlignmentDirectional.centerEnd,
              child: GlassBackButton(
                tooltip: context.l10n.commonBack,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            )
          : null,
      // Under the bar the title begins the page like every other one.
      centerTitle: inBar ? false : null,
      titleSpacing: back ? 14 : d.pageInsets.left,
      title: Text(
        widget.title,
        style: Theme.of(context).textTheme.headlineLarge,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
