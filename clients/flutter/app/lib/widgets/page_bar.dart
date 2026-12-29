// SPDX-License-Identifier: MPL-2.0
//
// The app bar of a pushed page in the v2 style (DSN-030 polish): the page
// title as large and calm as on Settings v2 (`headlineLarge`), on the
// transparent bar over the palette background.

import 'package:material_ui/material_ui.dart';

import '../theme/kinolune_theme.dart';

/// An [AppBar] whose [title] is the large page title of v2. [centerTitle]:
/// as [AppBar.centerTitle], the platform decides without it. [lead]: before
/// the title.
PreferredSizeWidget kLargeTitleBar(
  BuildContext context,
  String title, {
  List<Widget>? actions,
  bool? centerTitle,
  Widget? lead,
}) {
  final d = KDensity.of(context);
  final style = Theme.of(context).textTheme.headlineLarge;
  // On a TV «Назад» stands on the edge of the page, inside the part of the
  // picture every TV shows (DSN-054).
  final back =
      d.isTv && (ModalRoute.of(context)?.impliesAppBarDismissal ?? false);
  return AppBar(
    toolbarHeight: d.isTv ? 64 : 76,
    centerTitle: centerTitle,
    leadingWidth: back ? d.pageInsets.left + 48 : null,
    leading: back
        ? Align(
            alignment: AlignmentDirectional.centerEnd,
            child: const SizedBox.square(dimension: 48, child: BackButton()),
          )
        : null,
    titleSpacing: d.isTv ? (back ? 16 : d.pageInsets.left) : null,
    title: titleWithLead(
      lead,
      Text(title, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    actions: actions,
  );
}

/// [title] after [lead], if there is one. The name of a person is one word:
/// one that does not fit gets smaller, it is not cut (DSN-054).
Widget titleWithLead(Widget? lead, Widget title) => lead == null
    ? title
    : Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          lead,
          const SizedBox(width: 14),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: title,
            ),
          ),
        ],
      );
