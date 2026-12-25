// SPDX-License-Identifier: MPL-2.0
//
// The app bar of a pushed page in the v2 style (DSN-030 polish): the page
// title as large and calm as on Settings v2 (`headlineLarge`), on the
// transparent bar over the palette background.

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

/// An [AppBar] whose [title] is the large page title of v2. [centerTitle]:
/// as [AppBar.centerTitle], the platform decides without it.
PreferredSizeWidget kLargeTitleBar(
  BuildContext context,
  String title, {
  List<Widget>? actions,
  bool? centerTitle,
}) {
  final d = KDensity.of(context);
  final style = Theme.of(context).textTheme.headlineLarge;
  return AppBar(
    toolbarHeight: d.isTv ? 64 : 76,
    titleSpacing: d.isTv ? d.pageInsets.left : null,
    title: Text(
      title,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    actions: actions,
    centerTitle: centerTitle,
  );
}
