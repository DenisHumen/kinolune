// SPDX-License-Identifier: MPL-2.0
//
// DOC-015: open films for the demo library — Blender Foundation films under
// Creative Commons licences that allow showing their posters and stills.
// The overviews are ours; posters and stills are in assets/demo-films/ with
// their authors and licences in REUSE.toml and on the licence page
// ([kOpenFilmsNotice]). Used by the app's demo mode and the screenshots.

import '../integration/library.dart';
import '../widgets/artwork_image.dart' show kAssetArtScheme;

/// An open film of the demo library.
class OpenFilm {
  const OpenFilm({
    required this.slug,
    required this.title,
    required this.year,
    required this.seconds,
    required this.overview,
    required this.director,
    required this.genres,
    required this.licence,
  });

  final String slug;
  final String title;
  final int year;
  final int seconds;
  final String overview;
  final String director;
  final List<String> genres;

  /// SPDX id of the licence of the film's posters and stills.
  final String licence;

  String get id => 'movie-$slug';
  String get poster => '${kAssetArtScheme}assets/demo-films/$slug-poster.jpg';
  String get backdrop =>
      '${kAssetArtScheme}assets/demo-films/$slug-backdrop.jpg';
}

const _animation = 'Animation'; // l10n-ignore
const _short = 'Short'; // l10n-ignore

/// The open films, newest first.
const openFilms = <OpenFilm>[
  OpenFilm(
    slug: 'sintel',
    title: 'Sintel',
    year: 2010,
    seconds: 888,
    overview:
        'A young woman crosses a frozen, dangerous land in search of the baby '
        'dragon she once rescued and raised.',
    director: 'Colin Levy',
    genres: [_animation, 'Fantasy', _short], // l10n-ignore
    licence: 'CC-BY-3.0',
  ),
  OpenFilm(
    slug: 'spring',
    title: 'Spring',
    year: 2019,
    seconds: 464,
    overview:
        'A shepherd girl and her dog face ancient spirits to keep the cycle '
        'of life turning.',
    director: 'Andy Goralczyk',
    genres: [_animation, 'Fantasy', _short], // l10n-ignore
    licence: 'CC-BY-4.0',
  ),
  OpenFilm(
    slug: 'cosmos-laundromat',
    title: 'Cosmos Laundromat',
    year: 2015,
    seconds: 730,
    overview:
        'On a desolate island, a sheep who has had enough of life meets a '
        'strange salesman who offers him a trip through other worlds.',
    director: 'Mathieu Auvray',
    genres: [_animation, 'Comedy', _short], // l10n-ignore
    licence: 'CC-BY-4.0',
  ),
  OpenFilm(
    slug: 'tears-of-steel',
    title: 'Tears of Steel',
    year: 2012,
    seconds: 734,
    overview:
        'In a ruined future Amsterdam, scientists and soldiers try to stop an '
        'army of robots by reliving a breakup from long ago.',
    director: 'Ian Hubert',
    genres: ['Science Fiction', _short], // l10n-ignore
    licence: 'CC-BY-3.0',
  ),
  OpenFilm(
    slug: 'big-buck-bunny',
    title: 'Big Buck Bunny',
    year: 2008,
    seconds: 596,
    overview:
        'A big, gentle rabbit takes playful revenge on three rodents who '
        'bully the small creatures of his forest.',
    director: 'Sacha Goedegebure',
    genres: [_animation, 'Comedy', _short], // l10n-ignore
    licence: 'CC-BY-3.0',
  ),
  OpenFilm(
    slug: 'coffee-run',
    title: 'Coffee Run',
    year: 2020,
    seconds: 184,
    overview:
        'Fuelled by caffeine, a young woman runs through the bittersweet '
        'memories of her life.',
    director: 'Hjalti Hjálmarsson',
    genres: [_animation, _short],
    licence: 'CC-BY-4.0',
  ),
];

/// The open series of the demo library: Caminandes, one season of three.
const openShowSlug = 'caminandes';
const openShowId = 'show-$openShowSlug';
const openShowTitle = 'Caminandes';
const openShowDirector = 'Pablo Vazquez';
const openShowOverview =
    'Koro the llama keeps trying to get to the other side of the fence in '
    'the wilds of Patagonia.';
const openShowEpisodes = <(String, int, int, String)>[
  // title, year, seconds, overview
  (
    'Llama Drama',
    2013,
    90,
    'Koro wants to cross a road. It turns out harder than it looks.',
  ),
  (
    'Gran Dillama',
    2013,
    146,
    'The grass is always greener on the other side of the electric fence.',
  ),
  (
    'Llamigos',
    2016,
    150,
    'Koro meets Oti the penguin, and a battle over one red berry begins.',
  ),
];

/// Library items of [openFilms] and Caminandes, added [t0]-relative.
({List<LibraryItem> movies, LibraryItem show, List<LibraryItem> episodes})
openFilmItems(DateTime t0) {
  final movies = [
    for (final (i, f) in openFilms.indexed)
      LibraryItem(
        id: f.id,
        kind: ItemKind.movie,
        title: f.title,
        year: f.year,
        overview: f.overview,
        filePath: '/media/Movies/${f.title} (${f.year})/${f.title}.mkv',
        durationMs: f.seconds * 1000,
        posterUrl: f.poster,
        backdropUrl: f.backdrop,
        matchConfidence: 0.98,
        addedAt: t0.subtract(Duration(hours: 6 + i * 20)),
      ),
  ];
  const dir = '${kAssetArtScheme}assets/demo-films';
  final show = LibraryItem(
    id: openShowId,
    kind: ItemKind.show,
    title: openShowTitle,
    year: 2013,
    overview: openShowOverview,
    filePath: '/media/Shows/$openShowTitle',
    posterUrl: '$dir/$openShowSlug-poster.jpg',
    backdropUrl: '$dir/$openShowSlug-backdrop.jpg',
    matchConfidence: 0.98,
    addedAt: t0.subtract(const Duration(hours: 3)),
  );
  final episodes = [
    for (final (i, (title, year, seconds, overview))
        in openShowEpisodes.indexed)
      LibraryItem(
        id: '$openShowId-s1e${i + 1}',
        kind: ItemKind.episode,
        title: title,
        showId: openShowId,
        season: 1,
        episode: i + 1,
        year: year,
        overview: overview,
        filePath:
            '/media/Shows/$openShowTitle/Season 01/'
            '$openShowTitle - S01E0${i + 1}.mkv',
        durationMs: seconds * 1000,
        backdropUrl: '$dir/$openShowSlug-s1e${i + 1}.jpg',
        matchConfidence: 0.98,
      ),
  ];
  return (movies: movies, show: show, episodes: episodes);
}

/// Details of an open film or of Caminandes (real credits, no made-up
/// ratings or extras); null for other items.
ItemDetails? openFilmDetails(LibraryItem item) {
  if (item.id == openShowId) {
    return const ItemDetails(
      genres: [_animation, 'Comedy', _short], // l10n-ignore
      credits: [
        CreditPerson(name: openShowDirector, crew: true, job: 'Director'),
      ],
    );
  }
  if (item.showId == openShowId) {
    return ItemDetails(tech: _tech(item));
  }
  for (final f in openFilms) {
    if (f.id != item.id) continue;
    return ItemDetails(
      genres: f.genres,
      runtimeMs: f.seconds * 1000,
      credits: [CreditPerson(name: f.director, crew: true, job: 'Director')],
      tech: _tech(item),
    );
  }
  return null;
}

TechInfo _tech(LibraryItem item) => TechInfo(
  container: 'matroska,webm',
  sizeBytes: (item.durationMs ?? 0) * 1100,
  durationMs: item.durationMs,
  videoCodec: 'h264',
  videoProfile: 'High',
  width: 1920,
  height: 1080,
  bitDepth: 8,
  frameRate: 24,
  audioFormats: const ['aac'],
  audioLanguages: const ['eng'],
  subtitleLanguages: const ['eng'],
  filePath: item.filePath,
);

/// The licence page notice for the open films' posters and stills.
const kOpenFilmsNotice =
    'The demo library shows posters and stills of open films by the Blender '
    'Foundation (https://studio.blender.org/films/), from Wikimedia Commons: '
    'Big Buck Bunny (2008, (c) Blender Foundation, peach.blender.org), '
    'Sintel (2010, (c) Blender Foundation, durian.blender.org) and Tears of '
    'Steel (2012, (CC) Blender Foundation, mango.blender.org), and '
    'Caminandes: Llama Drama and Gran Dillama (2013, Blender Foundation, '
    'Pablo Vazquez), licensed under Creative Commons Attribution 3.0 '
    '(https://creativecommons.org/licenses/by/3.0/); Cosmos Laundromat '
    '(2015, Blender Foundation, Andy Goralczyk), Spring (2019, Blender '
    'Foundation, Andy Goralczyk), Coffee Run (2020, Blender Foundation) and '
    'Caminandes: Llamigos (2016, Blender Foundation), licensed under '
    'Creative Commons Attribution 4.0 '
    '(https://creativecommons.org/licenses/by/4.0/). The still of Sintel is '
    'a frame of its trailer. The images were resized '
    'and cropped; the films\' descriptions are our own. Builds with a clip '
    'in the demo play the Sintel trailer (2010, (c) Blender Foundation, '
    'durian.blender.org, Creative Commons Attribution 3.0), re-encoded at a '
    'lower resolution.';
