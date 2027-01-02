// SPDX-License-Identifier: MPL-2.0
//
// UI-066: every season of a show has its own poster and backdrop on the
// show card. The selected season's art comes from the core (TMDB season
// poster, the cover of an anime sequel's own AniList entry); what a season
// lacks is taken from a still of one of its episodes, then from the show's
// own art. A new season's images are loaded before the swap and then
// cross-faded in over the old ones, which stay fully visible until the new
// ones cover them: never a blank frame or a hard jump.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaTokens;

import '../integration/library.dart';
import '../widgets/artwork.dart' show kDemoArtScheme;
import '../widgets/artwork_image.dart';
import '../widgets/local_pictures.dart';

/// How long a season's art takes to fade in over the previous one.
const kSeasonArtFade = Duration(milliseconds: 350);

/// The poster and backdrop the hero of a Detail page shows.
@immutable
class DetailArt {
  const DetailArt({this.posterUrl, this.backdropUrl});

  /// The item's own art.
  DetailArt.of(BuildContext context, LibraryItem item)
    : posterUrl = posterOf(context, item),
      backdropUrl = item.backdropUrl;

  final String? posterUrl;
  final String? backdropUrl;

  @override
  bool operator ==(Object other) =>
      other is DetailArt &&
      other.posterUrl == posterUrl &&
      other.backdropUrl == backdropUrl;

  @override
  int get hashCode => Object.hash(posterUrl, backdropUrl);

  @override
  String toString() => 'DetailArt($posterUrl, $backdropUrl)';
}

String? _usable(String? u) => u == null || u.isEmpty ? null : u;

/// A TMDB episode still in the size the hero needs: the library keeps the
/// small one for the episode cards (`w300`), the hero is a whole screen.
String heroStillUrl(String url) => url.replaceFirstMapped(
  RegExp(r'^(https://image\.tmdb\.org/t/p/)w\d+/'),
  (m) => '${m[1]}original/',
);

/// The large picture of [show] on a TV, the same on Home and on its page, so
/// that it stays where it is on the way between them (DSN-067): the show's
/// own, else [still] of the episode it goes on with. The caller gives no
/// still that would tell what happens.
String? tvShowBackdrop(LibraryItem show, String? still) =>
    _usable(show.backdropUrl) ??
    switch (_usable(still)) {
      final s? => heroStillUrl(s),
      null => null,
    };

/// The art of [season] of [show]: its own poster and backdrop (in TMDB
/// order only: other orders number their seasons differently), else for
/// the backdrop a still of one of its episodes — the first one that has
/// one, never a not yet seen one with Hide Spoilers — else the show's
/// ([showPoster] and its backdrop).
DetailArt seasonArt({
  required LibraryItem show,
  required String? showPoster,
  required ItemDetails details,
  required ShowEpisodes episodes,
  required int season,
  required bool hideSpoilers,
}) {
  final own = episodes.order == EpisodeOrder.tmdb
      ? details.artOfSeason(season)
      : null;
  var backdrop = _usable(own?.backdropUrl);
  if (backdrop == null) {
    final showBackdrop = _usable(show.backdropUrl);
    final inSeason = episodes.inSeason(season)
      ..sort((a, b) => (a.item.episode ?? 0).compareTo(b.item.episode ?? 0));
    for (final e in inSeason) {
      final still = _usable(e.item.backdropUrl);
      // An episode without a still of its own may carry the show's art.
      if (still == null || still == showBackdrop) continue;
      if (hideSpoilers && e.unseen) continue;
      backdrop = heroStillUrl(still);
      break;
    }
  }
  return DetailArt(
    posterUrl: _usable(own?.posterUrl) ?? showPoster,
    backdropUrl: backdrop ?? show.backdropUrl,
  );
}

/// Loads the images of [art] into the image cache at the sizes the hero
/// and the poster decode them at, so the swap shows them at once. Errors
/// are ignored: the hero falls back as it always does.
Future<void> precacheDetailArt(BuildContext context, DetailArt art) {
  final screen = MediaQuery.sizeOf(context).width;
  final jobs = <Future<void>>[];
  void load(String? url, double width, {bool wholeScreen = false}) {
    final u = _usable(url);
    if (u == null || u.startsWith(kDemoArtScheme)) return;
    final px = decodeWidth(context, width);
    jobs.add(
      precacheImage(
        wholeScreen
            ? screenArtworkProvider(context, u, width: px).first
            : artworkProvider(u, width: px),
        context,
        onError: (_, _) {},
      ),
    );
  }

  load(art.backdropUrl, screen, wholeScreen: true);
  load(art.posterUrl, 200);
  return Future.wait(jobs).then((_) {}, onError: (_) {});
}

/// Fades a new picture ([artKey] changed) in over the previous one, which
/// stays fully visible underneath until the new one covers it. With
/// «Reduce motion» the picture is swapped at once.
class ArtCrossFade extends StatelessWidget {
  const ArtCrossFade({super.key, required this.artKey, required this.child});

  /// What the picture shows (its URL); a new value cross-fades.
  final Object? artKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : kSeasonArtFade,
      switchInCurve: PaTokens.motionCrossfadeArt.curve,
      layoutBuilder: (current, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?current]),
      transitionBuilder: _fadeIn,
      child: KeyedSubtree(key: ValueKey(artKey), child: child),
    );
  }

  /// The incoming picture fades in; the outgoing one stays opaque below.
  static Widget _fadeIn(Widget child, Animation<double> a) => AnimatedBuilder(
    animation: a,
    child: child,
    builder: (context, child) {
      final incoming =
          a.status == AnimationStatus.forward ||
          a.status == AnimationStatus.completed;
      return Opacity(opacity: incoming ? a.value.clamp(0, 1) : 1, child: child);
    },
  );
}
