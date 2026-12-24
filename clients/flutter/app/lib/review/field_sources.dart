// SPDX-License-Identifier: MPL-2.0
//
// Where the fields of a card came from (META-043): the list on the
// «Исправить распознавание» page, one line per source, and the credits a
// detail page owes to free texts and pictures (CC BY-SA asks for the
// author, the licence and a link next to the work itself).

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';

/// Brand names of the sources, not translated; Wikipedia has a name in
/// every language.
const _names = {
  'tmdb': 'TMDB', // l10n-ignore
  'tvdb': 'TheTVDB', // l10n-ignore
  'tvmaze': 'TVmaze', // l10n-ignore
  'wikidata': 'Wikidata', // l10n-ignore
  'commons': 'Wikimedia Commons', // l10n-ignore
  'anilist': 'AniList', // l10n-ignore
  'shikimori': 'Shikimori', // l10n-ignore
  'kitsu': 'Kitsu', // l10n-ignore
  'jikan': 'MyAnimeList', // l10n-ignore
};

String fieldSourceName(AppLocalizations l, String provider) =>
    provider == 'wikipedia' ? l.sourceWikipedia : _names[provider] ?? provider;

String? _fieldName(AppLocalizations l, String field) => switch (field) {
  'title' => l.sourceFieldTitle,
  'year' => l.sourceFieldYear,
  'runtime' => l.sourceFieldRuntime,
  'overview' => l.sourceFieldOverview,
  'genres' => l.sourceFieldGenres,
  'people' => l.sourceFieldPeople,
  'poster' => l.sourceFieldPoster,
  'backdrop' => l.sourceFieldBackdrop,
  _ => null,
};

/// Only pages of the web are opened: the address came from outside.
Uri? _page(String? url) {
  final u = url == null ? null : Uri.tryParse(url);
  return u != null && u.scheme == 'https' ? u : null;
}

/// «Откуда данные» of [itemId]: which source gave which fields. Nothing
/// for a title without provider data, or a library that does not know.
class FieldSourcesSection extends StatefulWidget {
  const FieldSourcesSection({super.key, required this.itemId});
  final String itemId;

  @override
  State<FieldSourcesSection> createState() => _FieldSourcesSectionState();
}

class _FieldSourcesSectionState extends State<FieldSourcesSection> {
  List<FieldSource> _sources = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final library = Services.read(context).library;
    if (library is! LibraryDetails) return;
    try {
      final d = await (library as LibraryDetails).details(widget.itemId);
      if (mounted) setState(() => _sources = d.fieldSources);
    } catch (_) {
      // The page is about the match; it works without this list.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_sources.isEmpty) return const SizedBox.shrink();
    final l = context.l10n;
    final theme = Theme.of(context);
    // Fields of the same page together, in the order of the card.
    final groups = <(String, String?), List<FieldSource>>{};
    for (final s in _sources) {
      if (_fieldName(l, s.field) == null) continue;
      groups.putIfAbsent((s.provider, s.url), () => []).add(s);
    }
    return Column(
      key: const ValueKey('field-sources'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.fieldSourcesTitle, style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        // One source may have two pages: a poster and a backdrop of Commons.
        for (final (i, MapEntry(key: (provider, url), value: fields))
            in groups.entries.indexed)
          _SourceRow(
            key: ValueKey('field-source-$i-$provider'),
            name: fieldSourceName(l, provider),
            fields: [
              for (final f in fields)
                f.agreed > 1
                    ? l.sourceFieldAgreed(_fieldName(l, f.field)!, f.agreed)
                    : _fieldName(l, f.field)!,
            ].join(', '),
            credit: {for (final f in fields) ?f.credit}.join(', '),
            page: _page(url),
          ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    super.key,
    required this.name,
    required this.fields,
    required this.credit,
    required this.page,
  });
  final String name;
  final String fields;
  final String credit;
  final Uri? page;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final open = KDensity.of(context).isTv ? null : page;
    return Row(
      children: [
        // The link stands by its source, not at the far edge of a wide page.
        Flexible(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: name, style: theme.textTheme.bodyMedium),
                  TextSpan(
                    text: [
                      '\n$fields',
                      if (credit.isNotEmpty) credit,
                    ].join(' · '),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (open != null)
          IconButton(
            tooltip: context.l10n.sourceOpen(name),
            icon: const Icon(Icons.open_in_new, size: 18),
            onPressed: () => unawaited(openExternalLink(open)),
          ),
      ],
    );
  }
}

/// The credits of [sources] that ask for one, under the description of a
/// detail page: «Описание: Википедия, CC BY-SA 4.0». A tap opens the page
/// of the source; a TV has nothing to open it with.
class SourceCredits extends StatelessWidget {
  const SourceCredits({super.key, required this.sources});
  final List<FieldSource> sources;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final style = Theme.of(context).textTheme.labelSmall
        ?.copyWith(color: KColors.textSecondary);
    // The same picture may be the poster and the backdrop.
    final seen = <String>{};
    final lines = [
      for (final s in sources)
        if (s.credit case final credit?
            when _fieldName(l, s.field) != null && seen.add('${s.url}$credit'))
          (
            text: l.sourceCredit(
              _fieldName(l, s.field)!,
              fieldSourceName(l, s.provider),
              credit,
            ),
            page: d.isTv ? null : _page(s.url),
          ),
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('source-credits'),
      width: d.isCompact(context) ? double.infinity : null,
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 16,
        children: [
          for (final line in lines)
            Semantics(
              link: line.page != null,
              child: InkWell(
                canRequestFocus: line.page != null,
                onTap: line.page == null
                    ? null
                    : () => unawaited(openExternalLink(line.page!)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(line.text, style: style),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
