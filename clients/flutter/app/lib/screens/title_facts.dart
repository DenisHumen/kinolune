// SPDX-License-Identifier: MPL-2.0
//
// What a banner and the previews of a title say besides its row in the
// library: genres, runtime, ratings, the logo and the age (DSN-030,
// BUG-203). Read once per title and kept for the last ones shown.

import 'dart:async';

import 'package:intl/intl.dart' show NumberFormat;
import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../widgets/format.dart';
import '../widgets/genre_names.dart';

/// Details of a title and the least age of its viewer, if it is known.
typedef TitleFacts = ({ItemDetails? details, int? minAge});

/// Builds with the facts of [item]: what is remembered at once, the rest
/// when it is read.
class TitleFactsBuilder extends StatefulWidget {
  const TitleFactsBuilder({
    super.key,
    required this.item,
    required this.builder,
  });

  final LibraryItem item;
  final Widget Function(BuildContext context, TitleFacts facts) builder;

  @override
  State<TitleFactsBuilder> createState() => _TitleFactsBuilderState();
}

class _TitleFactsBuilderState extends State<TitleFactsBuilder> {
  static const TitleFacts _none = (details: null, minAge: null);
  static final _cache = <String, TitleFacts>{};
  TitleFacts _facts = _none;

  @override
  void initState() {
    super.initState();
    _show();
  }

  @override
  void didUpdateWidget(TitleFactsBuilder old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) _show();
  }

  void _show() {
    final known = _cache[widget.item.id];
    _facts = known ?? _none;
    if (known == null) unawaited(_load(widget.item.id));
  }

  Future<void> _load(String id) async {
    final services = context
        .getInheritedWidgetOfExactType<Services>()
        ?.notifier;
    if (services == null) return;
    ItemDetails? details;
    int? minAge;
    try {
      if (services.library case final LibraryDetails library) {
        details = await library.details(id);
      }
      for (final r
          in await services.profiles?.contentRatings(id) ??
              const <ContentRating>[]) {
        minAge ??= r.minAge;
      }
    } catch (_) {
      // The banner shows what the item row has.
    }
    if (details == null) return;
    if (_cache.length > 64) _cache.remove(_cache.keys.first);
    final facts = (details: details, minAge: minAge);
    _cache[id] = facts;
    if (mounted && widget.item.id == id) setState(() => _facts = facts);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _facts);
}

/// «2016 · Drama, Science fiction · 1 h 56 min · 16+ · ★ 7.6»; [lead]
/// stands instead of the year.
String titleFactsLine(
  AppLocalizations l,
  LibraryItem item,
  TitleFacts facts, {
  String? lead,
}) {
  final details = facts.details;
  final rating = details?.ratings.firstOrNull;
  return [
    if (lead != null) lead else if (item.year case final y?) '$y',
    if (details != null && details.genres.isNotEmpty)
      details.genres.take(2).map((g) => genreName(l, g)).join(', '),
    // The length of the file first (BUG-519); a show has none.
    formatRuntime(l, item.durationMs ?? details?.runtimeMs),
    if (facts.minAge case final age? when age > 0) '$age+',
    if (rating != null)
      '★ ${NumberFormat('0.0', l.localeName).format(rating.value)}',
  ].where((s) => s.isNotEmpty).join('  ·  ');
}
