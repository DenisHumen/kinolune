// SPDX-License-Identifier: MPL-2.0
//
// Demo library: fictional, project-original titles and descriptions. Artwork is
// generated in code (lib/widgets/artwork.dart), so no third-party assets.

import '../integration/library.dart';
import '../widgets/artwork.dart' show kDemoArtScheme;
import 'open_films.dart';

class DemoLibraryData {
  DemoLibraryData({
    required this.movies,
    required this.shows,
    required this.episodes,
    required this.tracks,
    required this.progress,
  });

  final List<LibraryItem> movies;
  final List<LibraryItem> shows;
  final List<LibraryItem> episodes;
  final List<LibraryItem> tracks;
  final List<Progress> progress;
}

const _movies = <(String, int, int, String)>[
  (
    'The Quiet Orbit',
    2024,
    118,
    'A lone engineer aboard a failing relay station starts receiving messages from the crew that left her behind — dated ten years in the future.',
  ),
  (
    'Harbor Lights',
    2023,
    104,
    'Two rival ferry captains are forced to share one boat for a winter of storms, smugglers and surprisingly good soup.',
  ),
  (
    'Northbound',
    2022,
    126,
    'A night train across the tundra, a stolen violin and a conductor who never seems to sleep.',
  ),
  (
    'Paper Lanterns',
    2021,
    97,
    'On the last night of the festival, a shy cartographer maps the city by the lanterns its people release.',
  ),
  (
    'The Last Lighthouse',
    2020,
    112,
    'An automated lighthouse wakes up after a century and decides the coast still needs a keeper.',
  ),
  (
    'Glass Horizon',
    2024,
    131,
    'A desert architect builds a city of mirrors and discovers that some reflections refuse to leave.',
  ),
  (
    'Midnight Cartographer',
    2019,
    109,
    'Every map she draws comes true by morning. Her newest commission is a map of someone else\'s past.',
  ),
  (
    'Salt & Ember',
    2023,
    101,
    'A chef and a fire-lookout trade letters across a valley that is slowly catching fire.',
  ),
  (
    'Low Tide',
    2018,
    94,
    'Three siblings return to their mother\'s island and find the sea has given back what it took.',
  ),
  (
    'Copper Sky',
    2025,
    122,
    'When the sky over a mining town turns copper, a geologist has three days to explain why.',
  ),
  (
    'Atlas of Small Things',
    2021,
    88,
    'A documentary-style comedy about a museum devoted entirely to objects smaller than a coin.',
  ),
  (
    'The Long Weekend',
    2022,
    99,
    'A family reunion in a house with too many clocks, all of them slightly wrong.',
  ),
  (
    'Kites over Kestrel Bay',
    2020,
    106,
    'An eleven-year-old enters the national kite championship with a kite made of her grandfather\'s maps.',
  ),
  (
    'Static Bloom',
    2025,
    115,
    'A radio host discovers that the dead air between stations is full of flowers — and they are listening.',
  ),
];

const _shows = <(String, int, int, int, String)>[
  // title, year, seasons, episodes per season, overview
  (
    'Moonlit Bureau',
    2022,
    3,
    8,
    'A night-shift office that handles complaints about the Moon. Nobody knows who files them.',
  ),
  (
    'Coastline',
    2021,
    2,
    6,
    'Lifeguards, surfers and one very stubborn seal share a stretch of northern beach.',
  ),
  (
    'The Archive',
    2023,
    2,
    10,
    'Librarians of a vast underground archive catalogue stories that have not been written yet.',
  ),
  (
    'Signal Fires',
    2024,
    1,
    8,
    'Mountain villages relight an ancient chain of beacons when the network goes dark.',
  ),
  (
    'Orchard Street',
    2019,
    4,
    6,
    'A gentle comedy about the people who keep a city orchard alive through four seasons.',
  ),
];

const _episodeTitles = <String>[
  'Pilot',
  'The Night Desk',
  'Lunar Paperwork',
  'Low Orbit',
  'The Visitor',
  'Half Light',
  'Small Hours',
  'Crossing',
  'Paper Trails',
  'Undertow',
  'Second Sunrise',
  'The Long Way Round',
];

const _albums = <(String, String, int, List<String>)>[
  (
    'Nocturne Avenue',
    'Velvet Static',
    2023,
    [
      'Streetlamp Waltz',
      'After Hours',
      'Neon Rain',
      'Slow Taxi',
      'Moonwalk Blues',
      'Last Call',
      'Dawn Bus',
    ],
  ),
  (
    'Analog Dawn',
    'The Lumen Set',
    2021,
    [
      'Warm Tubes',
      'Tape Hiss Sunrise',
      'Polaroid',
      'Signal Path',
      'Overdub',
      'Low Pass',
    ],
  ),
  (
    'Tides & Tunnels',
    'Mara Quill',
    2024,
    ['Undertow', 'Lantern', 'Saltwater Choir', 'Tunnel Vision', 'Harbor Song'],
  ),
  (
    'Paper Planets',
    'Orbit Kids',
    2022,
    [
      'Countdown',
      'Zero G',
      'Paper Planets',
      'Mission Control',
      'Re-entry',
      'Splashdown',
    ],
  ),
  (
    'Quiet Machines',
    'Hollow Pines',
    2020,
    ['Idle', 'Fan Noise', 'Standby', 'Wake on LAN', 'Shutdown Sequence'],
  ),
];

/// Media files of the demo source the library has no item for (UI-006).
const demoLooseFiles = [
  '/media/Home Videos/Beach day 2019.mp4',
  '/media/Home Videos/Birthday party.mkv',
  '/media/Home Videos/Old camcorder tapes.iso',
];

/// The demo library; with [openFilms] (DOC-015) the open films and
/// Caminandes come first, with real posters, and lead «Continue Watching».
DemoLibraryData buildDemoLibraryData({DateTime? now, bool openFilms = false}) {
  final t0 = now ?? DateTime(2026, 11, 13, 20);
  final open = openFilms ? openFilmItems(t0) : null;
  final movies = <LibraryItem>[...?open?.movies];
  for (var i = 0; i < _movies.length; i++) {
    final (title, year, minutes, overview) = _movies[i];
    final slug = _slug(title);
    movies.add(
      LibraryItem(
        id: 'movie-$slug',
        kind: ItemKind.movie,
        title: title,
        year: year,
        overview: overview,
        filePath: '/media/Movies/$title ($year)/$title.$year.1080p.mkv',
        durationMs: minutes * 60000,
        posterUrl: '${kDemoArtScheme}poster',
        backdropUrl: '${kDemoArtScheme}backdrop',
        matchConfidence: i == 6 ? 0.62 : 0.9 + (i % 3) * 0.03,
        addedAt: t0.subtract(Duration(days: 3 + i * 5)),
      ),
    );
  }

  final shows = <LibraryItem>[if (open != null) open.show];
  final episodes = <LibraryItem>[...?open?.episodes];
  for (var i = 0; i < _shows.length; i++) {
    final (title, year, seasons, perSeason, overview) = _shows[i];
    final showId = 'show-${_slug(title)}';
    shows.add(
      LibraryItem(
        id: showId,
        kind: ItemKind.show,
        title: title,
        year: year,
        overview: overview,
        filePath: '/media/Shows/$title',
        posterUrl: '${kDemoArtScheme}poster',
        backdropUrl: '${kDemoArtScheme}backdrop',
        matchConfidence: 0.95,
        addedAt: t0.subtract(Duration(days: 2 + i * 6)),
      ),
    );
    for (var s = 1; s <= seasons; s++) {
      for (var e = 1; e <= perSeason; e++) {
        final epTitle = _episodeTitles[(e - 1 + s + i) % _episodeTitles.length];
        episodes.add(
          LibraryItem(
            id: '$showId-s${s}e$e',
            kind: ItemKind.episode,
            title: epTitle,
            showId: showId,
            season: s,
            episode: e,
            year: year + s - 1,
            overview:
                'Episode $e of season $s of $title. ${e.isOdd ? 'A quiet case turns out to be anything but.' : 'Old friends return with new problems.'}',
            filePath:
                '/media/Shows/$title/Season ${s.toString().padLeft(2, '0')}/'
                '$title - S${s.toString().padLeft(2, '0')}E${e.toString().padLeft(2, '0')}.mkv',
            durationMs: (38 + (e * 7 + s) % 17) * 60000,
            backdropUrl: '${kDemoArtScheme}still',
            matchConfidence: 0.97,
          ),
        );
      }
    }
  }

  final tracks = <LibraryItem>[];
  for (final (a, (album, artist, year, names)) in _albums.indexed) {
    for (var n = 0; n < names.length; n++) {
      tracks.add(
        LibraryItem(
          id: 'track-${_slug(album)}-${n + 1}',
          kind: ItemKind.track,
          title: names[n],
          artist: artist,
          album: album,
          year: year,
          trackNumber: n + 1,
          posterUrl: '${kDemoArtScheme}album',
          filePath:
              '/media/Music/$artist/$album/${(n + 1).toString().padLeft(2, '0')} ${names[n]}.flac',
          durationMs: (150 + (n * 37 + album.length * 11) % 130) * 1000,
          addedAt: t0.subtract(Duration(days: 2 + a * 9)),
        ),
      );
    }
  }

  Progress p(String id, double fraction, int durationMs, int hoursAgo) =>
      Progress(
        itemId: id,
        positionMs: (durationMs * fraction).round(),
        durationMs: durationMs,
        updatedAt: t0.subtract(Duration(hours: hoursAgo)),
      );
  final byId = {
    for (final x in [...movies, ...episodes]) x.id: x,
  };
  int dur(String id) => byId[id]!.durationMs!;
  final progress = <Progress>[
    // Open films lead «Continue Watching» (minutes ago).
    if (open != null)
      for (final (id, f, minutes) in [
        ('movie-sintel', .46, 10),
        ('$openShowId-s1e2', .58, 25),
        ('movie-tears-of-steel', .27, 40),
      ])
        Progress(
          itemId: id,
          positionMs: (dur(id) * f).round(),
          durationMs: dur(id),
          updatedAt: t0.subtract(Duration(minutes: minutes)),
        ),
    p('movie-the-quiet-orbit', .42, dur('movie-the-quiet-orbit'), 1),
    p('show-moonlit-bureau-s2e4', .67, dur('show-moonlit-bureau-s2e4'), 3),
    p('movie-northbound', .18, dur('movie-northbound'), 26),
    p('show-the-archive-s1e7', .81, dur('show-the-archive-s1e7'), 30),
    p('movie-salt-ember', .55, dur('movie-salt-ember'), 52),
    p('show-coastline-s1e2', .30, dur('show-coastline-s1e2'), 80),
    // Finished episodes: Home's Up Next offers the following ones (UI-007).
    for (final (id, hoursAgo) in const [
      ('show-signal-fires-s1e3', 5),
      ('show-orchard-street-s2e6', 40),
    ])
      Progress(
        itemId: id,
        positionMs: dur(id),
        durationMs: dur(id),
        updatedAt: t0.subtract(Duration(hours: hoursAgo)),
        watched: true,
      ),
  ];

  return DemoLibraryData(
    movies: movies,
    shows: shows,
    episodes: episodes,
    tracks: tracks,
    progress: progress,
  );
}

String _slug(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'^-|-$'), '');

// ------------------------------------------------------------ details (UI-009)

/// A demo collection of three coastal films (UI-009 collection row).
const demoCollectionName = 'Coastal Tales';
const demoCollectionIds = [
  'movie-harbor-lights',
  'movie-the-last-lighthouse',
  'movie-low-tide',
];

// Fictional people for the demo cast.
const _demoPeople = [
  'Mara Lindqvist',
  'Tomas Arden',
  'Ines Okafor',
  'Leo Brandt',
  'Yuki Hanamura',
  'Pavel Rook',
  'Clara Vey',
  'Ade Mensah',
  'Nora Sallis',
  'Ilya Vetrov',
];
const _demoRoles = [
  'The Engineer',
  'Harbor Master',
  'The Conductor',
  'Night Clerk',
  'The Cartographer',
  'Radio Host',
];

int _hash(String s) {
  var h = 0;
  for (final c in s.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return h;
}

/// Made-up details of a demo movie: a rating, fictional cast and crew, a
/// trailer and a featurette, and probe data that differs by title (4K Dolby
/// Vision with Atmos, 4K HDR10 with DTS-HD MA, 1080p SDR).
ItemDetails demoDetails(LibraryItem movie, {List<String> genres = const []}) {
  final h = _hash(movie.id);
  final slash = movie.filePath.lastIndexOf('/');
  final dir = slash > 0 ? movie.filePath.substring(0, slash) : '/media';
  final kind = h % 3;
  return ItemDetails(
    genres: genres,
    runtimeMs: movie.durationMs,
    ratings: [
      ExternalRating(source: 'tmdb', value: 6.4 + (h % 25) / 10, votes: 1200),
    ],
    externalIds: [
      ExternalId(provider: 'tmdb', kind: 'movie', id: '${h % 100000}'),
    ],
    credits: [
      for (var i = 0; i < 6; i++)
        CreditPerson(
          name: _demoPeople[(h + i * 3) % _demoPeople.length],
          character: _demoRoles[(h + i) % _demoRoles.length],
          personRef: 'demo:${(h + i) % 97}',
          photoUrl: i.isEven ? '${kDemoArtScheme}person' : null,
        ),
      CreditPerson(
        name: _demoPeople[(h + 1) % _demoPeople.length],
        crew: true,
        job: 'Director',
      ),
      CreditPerson(
        name: _demoPeople[(h + 4) % _demoPeople.length],
        crew: true,
        job: 'Screenplay',
      ),
    ],
    extras: [
      MediaExtra(
        title: '${movie.title} Trailer',
        kind: MediaExtraKind.trailer,
        filePath: '$dir/Trailers/${movie.title} Trailer.mkv',
        durationMs: 142000,
      ),
      MediaExtra(
        title: 'Making of',
        kind: MediaExtraKind.featurette,
        filePath: '$dir/Featurettes/Making of.mkv',
        durationMs: 734000,
      ),
    ],
    tech: TechInfo(
      container: 'matroska,webm',
      sizeBytes: switch (kind) {
        0 => 58400000000,
        1 => 21300000000,
        _ => 9800000000,
      },
      durationMs: movie.durationMs,
      videoCodec: 'hevc',
      videoProfile: 'Main 10',
      width: kind == 2 ? 1920 : 3840,
      height: kind == 2 ? 800 : 1600,
      bitDepth: kind == 2 ? 8 : 10,
      frameRate: 24000 / 1001,
      hdr: switch (kind) {
        0 => const [HdrFormat.dolbyVision, HdrFormat.hdr10],
        1 => const [HdrFormat.hdr10],
        _ => const [],
      },
      audioFormats: switch (kind) {
        0 => const ['truehd', 'atmos', 'ac3'],
        1 => const ['dts_hd_ma', 'ac3'],
        _ => const ['eac3', 'aac'],
      },
      audioLanguages: const ['eng', 'rus'],
      subtitleLanguages: const ['eng', 'rus'],
      filePath: movie.filePath,
    ),
  );
}

/// Made-up details of a demo show (UI-010): genres, a rating and the cast
/// of [demoDetails], without extras and probe data (episodes have those).
ItemDetails demoShowDetails(
  LibraryItem show, {
  List<String> genres = const [],
}) {
  final d = demoDetails(show, genres: genres);
  return ItemDetails(
    genres: d.genres,
    ratings: d.ratings,
    externalIds: [
      for (final x in d.externalIds)
        ExternalId(provider: x.provider, kind: 'tv', id: x.id),
    ],
    credits: d.credits,
  );
}

/// Probe data of a demo episode (UI-010 technical info of the next episode).
ItemDetails demoEpisodeDetails(LibraryItem episode) =>
    ItemDetails(tech: demoDetails(episode).tech);

/// AniDB numbering of a demo show (UI-010 episode order): "The Archive" is
/// two AniDB entries of 13 and 7 episodes over its two TMDB seasons of 10.
Map<String, (int, int)> demoAnidbOrder(String showId) {
  if (showId != 'show-the-archive') return const {};
  return {
    for (var n = 1; n <= 20; n++)
      '$showId-s${n <= 10 ? 1 : 2}e${n <= 10 ? n : n - 10}': n <= 13
          ? (1, n)
          : (2, n - 13),
  };
}

/// Music details of the demo albums (MUS-004): album artist, genre,
/// composer, discs, stream format and whether the files are on the device.
const _demoMusic =
    <
      String,
      (
        String genre,
        String? composer,
        String codec,
        int rate,
        int? bits,
        int? kbps,
        bool local,
        int discs,
      )
    >{
      'Nocturne Avenue': ('Jazz', null, 'flac', 96000, 24, null, true, 2),
      'Analog Dawn': ('Electronic', null, 'flac', 44100, 16, null, true, 1),
      'Tides & Tunnels': ('Folk', null, 'alac', 48000, 24, null, false, 1),
      'Paper Planets': ('Pop', null, 'mp3', 44100, null, 320, true, 1),
      'Quiet Machines': (
        'Ambient',
        'E. Marlowe',
        'flac',
        192000,
        24,
        null,
        true,
        1,
      ),
    };

/// MusicBrainz-like album data of demo albums (META-021; made up):
/// genres, label, first release year.
const _demoAlbumMetadata = <String, (List<String>, String, int?)>{
  'Nocturne Avenue': (['Jazz', 'Soul Jazz'], 'Lantern Street Records', 2019),
  'Analog Dawn': (['Electronic', 'Synth-Pop'], 'Tape Loop Audio', null),
};

/// MusicBrainz-like data of demo artists (META-021; made up).
const demoArtistInfos = [
  MusicArtistInfo(
    name: 'Velvet Static',
    mbid: '00000000-0000-4000-8000-000000000001',
    kind: 'Group',
    country: 'XW',
    beginDate: '2012',
    genres: ['Jazz', 'Soul Jazz'],
  ),
  MusicArtistInfo(
    name: 'The Lumen Set',
    mbid: '00000000-0000-4000-8000-000000000002',
    kind: 'Group',
    country: 'XW',
    beginDate: '2008',
    endDate: '2024',
    genres: ['Electronic'],
  ),
];

/// Plays of demo tracks: (album, track number) → (count, hours ago).
const _demoPlays = <(String, int), (int, int)>{
  ('Nocturne Avenue', 3): (14, 2),
  ('Nocturne Avenue', 1): (9, 30),
  ('Analog Dawn', 2): (11, 5),
  ('Tides & Tunnels', 1): (6, 1),
  ('Quiet Machines', 4): (3, 50),
  ('Paper Planets', 2): (2, 80),
};

/// A demo track with its music details; [plays] adds plays counted in
/// this run (track id → count and last play).
MusicTrack demoMusicTrack(
  LibraryItem t, {
  Map<String, (int, DateTime)> plays = const {},
  DateTime? now,
}) {
  final t0 = now ?? DateTime(2026, 11, 13, 20);
  final info = _demoMusic[t.album];
  if (info == null) return MusicTrack.fromItem(t);
  final (genre, composer, codec, rate, bits, kbps, local, discs) = info;
  final n = t.trackNumber ?? 1;
  final count = _albums.firstWhere((a) => a.$1 == t.album).$4.length;
  final perDisc = (count / discs).ceil();
  final disc = discs > 1 ? (n - 1) ~/ perDisc + 1 : null;
  final base = _demoPlays[(t.album!, n)];
  final extra = plays[t.id];
  // A guest on one track: "appears on" of the artist page.
  final guest = t.album == 'Analog Dawn' && n == 3 ? 'Mara Quill' : null;
  final meta = _demoAlbumMetadata[t.album];
  return MusicTrack(
    item: discs > 1 ? _renumbered(t, (n - 1) % perDisc + 1) : t,
    albumArtists: [?t.artist],
    albumYear: t.year,
    artists: [?t.artist, ?guest],
    composers: [?composer],
    genres: [genre],
    discNumber: disc,
    discTotal: discs > 1 ? discs : null,
    codec: codec,
    lossless: codec != 'mp3',
    sampleRateHz: rate,
    bitDepth: bits,
    channels: 2,
    bitrateKbps: kbps,
    local: local,
    playCount: (base?.$1 ?? 0) + (extra?.$1 ?? 0),
    lastPlayedAt:
        extra?.$2 ??
        (base == null ? null : t0.subtract(Duration(hours: base.$2))),
    albumGenres: meta?.$1 ?? const [],
    label: meta?.$2,
    originalYear: meta?.$3,
    albumType: meta == null ? null : 'Album',
  );
}

LibraryItem _renumbered(LibraryItem t, int n) => LibraryItem(
  id: t.id,
  kind: t.kind,
  title: t.title,
  filePath: t.filePath,
  artist: t.artist,
  album: t.album,
  year: t.year,
  trackNumber: n,
  posterUrl: t.posterUrl,
  durationMs: t.durationMs,
  addedAt: t.addedAt,
);
