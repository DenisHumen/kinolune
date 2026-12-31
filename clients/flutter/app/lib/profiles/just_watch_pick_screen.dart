// SPDX-License-Identifier: MPL-2.0
//
// UI-084: what a "just watch" profile (UI-047) shows is its favourites, and
// the mode has no library to add them from. A grown-up opens this page with
// the parent PIN and ticks movies and shows; a tick is a favourite of the
// active profile. Only titles the profile may see are offered.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../errors/friendly_errors.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../screens/library_lists_ui.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/cards.dart';
import '../widgets/focusable.dart';
import '../widgets/local_pictures.dart';
import '../widgets/named_field.dart';
import 'profile_flows.dart';

/// Asks for the parent PIN, then opens the page.
Future<void> pickJustWatch(BuildContext context) async {
  final ok = await askGrownUp(
    context,
    why: context.l10n.justWatchPickParentPin,
  );
  if (!ok || !context.mounted) return;
  await Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const JustWatchPickScreen()));
}

class JustWatchPickScreen extends StatefulWidget {
  const JustWatchPickScreen({super.key});

  @override
  State<JustWatchPickScreen> createState() => _JustWatchPickScreenState();
}

class _JustWatchPickScreenState extends State<JustWatchPickScreen> {
  final _search = TextEditingController();
  final _subs = <StreamSubscription<Object?>>[];
  LibraryLists? _lists;
  bool _started = false;

  /// Null until the first answer.
  List<LibraryItem>? _movies, _shows;
  Set<String> _picked = const {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final lib = Services.of(context).library;
    _subs
      ..add(lib.movies().listen((v) => setState(() => _movies = v)))
      ..add(lib.shows().listen((v) => setState(() => _shows = v)));
    if (lib case final LibraryLists lists) {
      _lists = lists;
      _subs.add(
        lists.favorites().listen(
          (v) => setState(() => _picked = {for (final i in v) i.id}),
        ),
      );
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _search.dispose();
    super.dispose();
  }

  Future<void> _toggle(LibraryItem item) async {
    final lists = _lists;
    if (lists == null) return;
    try {
      await setFavorite(
        context,
        lists,
        item,
        !_picked.contains(item.id),
        // The tick on the poster says it.
        confirm: false,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(errorTextOf(context.l10n, e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final scaler = MediaQuery.textScalerOf(context);
    final loading = _movies == null || _shows == null;
    final all = [...?_movies, ...?_shows];
    final words = _search.text.trim().toLowerCase();
    final shown = words.isEmpty
        ? all
        : [
            for (final i in all)
              if (i.title.toLowerCase().contains(words)) i,
          ];
    final side = EdgeInsets.only(
      left: d.pageInsets.left,
      right: d.pageInsets.right,
    );
    return Scaffold(
      key: const ValueKey('just-watch-pick-screen'),
      body: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: PageTitle(
                l.justWatchPickTitle,
                top: d.isTv ? 24 : 16,
                trailing: KButton(
                  key: const ValueKey('just-watch-pick-done'),
                  icon: Icons.check_rounded,
                  label: l.justWatchPickDone,
                  primary: true,
                  autofocus: d.isTv,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
            ),
            SliverPadding(
              padding: side.copyWith(bottom: 16),
              sliver: SliverToBoxAdapter(
                child: Text(
                  l.justWatchPickHint,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: KColors.textSecondary),
                ),
              ),
            ),
            if (all.isNotEmpty)
              SliverPadding(
                padding: side.copyWith(bottom: 18),
                sliver: SliverToBoxAdapter(
                  child: NamedField(
                    name: l.justWatchPickSearch,
                    controller: _search,
                    child: TextField(
                      autocorrect: false,
                      key: const ValueKey('just-watch-pick-search'),
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search),
                        hintText: l.justWatchPickSearch,
                      ),
                    ),
                  ),
                ),
              ),
            if (shown.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: loading
                    ? const SizedBox.shrink()
                    : EmptyState(
                        key: const ValueKey('just-watch-pick-empty'),
                        icon: Icons.movie_outlined,
                        title: all.isEmpty
                            ? l.justWatchPickEmpty
                            : l.justWatchPickNothing,
                      ),
              )
            else
              SliverPadding(
                padding: side.copyWith(bottom: d.bottomOf(context) + 24),
                sliver: SliverGrid(
                  gridDelegate: CardGridDelegate(
                    foldGutter: d.foldGutter,
                    // The grid of the library: three posters across a
                    // phone, two with large text.
                    minItemWidth: d.isTv
                        ? d.posterWidth * .8
                        : !d.isCompact(context)
                        ? d.posterWidth
                        : scaler.scale(10) > 15
                        ? 140
                        : 92,
                    mainSpacing: d.isTv ? 22 : 16,
                    crossSpacing: d.gap,
                    artAspect: 1.5,
                    extraHeight: cardCaptionHeight(d, scaler),
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, i) => _PickCard(
                      key: ValueKey('just-watch-pick-${shown[i].id}'),
                      item: shown[i],
                      picked: _picked.contains(shown[i].id),
                      onToggle: () => unawaited(_toggle(shown[i])),
                    ),
                    childCount: shown.length,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A poster with a tick: on or off.
class _PickCard extends StatelessWidget {
  const _PickCard({
    super.key,
    required this.item,
    required this.picked,
    required this.onToggle,
  });

  final LibraryItem item;
  final bool picked;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final size = d.isTv ? 34.0 : 28.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        KFocusable(
          onActivate: onToggle,
          focusScale: d.focusScalePoster,
          toggled: picked,
          semanticLabel: item.year == null
              ? item.title
              : '${item.title}, ${item.year}',
          builder: (context, _) => AspectRatio(
            aspectRatio: 2 / 3,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Artwork(
                  url: posterOf(context, item),
                  seed: item.id,
                  style: ArtStyle.poster,
                  title: item.title,
                  subtitle: item.year?.toString(),
                ),
                // The tick is light and so are many posters: the frame shows
                // the choice on any of them.
                if (picked)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(d.cardRadius),
                      border: Border.all(color: KColors.accent, width: 3),
                    ),
                  ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: AnimatedContainer(
                    duration: KMotion.focus,
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: picked
                          ? KColors.accent
                          : KColors.sunken.withValues(alpha: .6),
                      border: Border.all(
                        color: picked ? KColors.sunken : KColors.onArt,
                        width: 2,
                      ),
                    ),
                    child: picked
                        ? Icon(
                            Icons.check_rounded,
                            size: size * .64,
                            color: KColors.onAccent,
                          )
                        : null,
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: d.isTv ? 10 : 8),
        ExcludeSemantics(
          child: Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall,
          ),
        ),
        ExcludeSemantics(
          child: Text(
            item.year?.toString() ?? '',
            maxLines: 1,
            style: theme.textTheme.labelSmall,
          ),
        ),
      ],
    );
  }
}
