// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../shell/film_route.dart';
import '../sources/server_family.dart' show isFamilyItem;
import 'family_sources_sheet.dart';
import 'movie_detail_screen.dart';
import 'show_detail_screen.dart';

/// Opens the detail page for [item] in the current (section) navigator.
void openItem(BuildContext context, LibraryItem item, {LibraryItem? show}) {
  // SRV-025: a title only the user's servers have.
  if (isFamilyItem(item)) {
    unawaited(openFamilyTitle(context, item));
    return;
  }
  final Widget page = switch (item.kind) {
    ItemKind.movie => MovieDetailScreen(item: item),
    ItemKind.show => ShowDetailScreen(show: item),
    ItemKind.episode when show != null => ShowDetailScreen(
      show: show,
      initialSeason: item.season,
    ),
    _ => MovieDetailScreen(item: item),
  };
  // DSN-053: out of the poster that was activated, when there was one.
  Navigator.of(context).push(filmRoute(context, item.id, (_) => page));
}
