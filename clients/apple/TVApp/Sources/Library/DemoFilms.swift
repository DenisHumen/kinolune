// SPDX-License-Identifier: MPL-2.0
// DOC-014: the films of the README screenshots — the open Blender films of
// the Flutter demo library (clients/flutter/app/lib/fakes/open_films.dart)
// inside ``FixtureLibrary``. The posters are not part of the app: launch it
// with `-fixture-library -demo-films <clients/flutter/app/assets/demo-films>`
// (scripts/readme-shots.sh does).
import Foundation

struct DemoFilms: Sendable {
    /// Launch argument; the directory with the pictures follows it.
    static let launchArgument = "-demo-films"

    /// The films of this launch, nil without the argument.
    static let current = DemoFilms(arguments: ProcessInfo.processInfo.arguments)

    let movies: [TVItem]
    let show: TVItem
    let episodes: [TVItem]

    init?(arguments: [String]) {
        guard let at = arguments.firstIndex(of: Self.launchArgument), at + 1 < arguments.count else { return nil }
        self.init(pictures: URL(fileURLWithPath: arguments[at + 1], isDirectory: true))
    }

    init(pictures: URL) {
        let picture = { (name: String) in pictures.appendingPathComponent("\(name).jpg") }
        movies = Self.films.enumerated().map { index, film in
            TVItem(
                id: "m\(index + 1)", kind: .movie, title: film.title, year: film.year,
                overview: film.overview, durationMs: film.seconds * 1000,
                posterURL: picture("\(film.slug)-poster"), backdropURL: picture("\(film.slug)-backdrop"),
                progress: film.progress
            )
        }
        let title = "Caminandes"
        show = TVItem(
            id: "s1", kind: .show, title: title, year: 2013,
            overview: "Koro the llama keeps trying to get to the other side of the fence in the wilds of Patagonia.",
            posterURL: picture("caminandes-poster"), backdropURL: picture("caminandes-backdrop")
        )
        episodes = Self.parts.enumerated().map { index, part in
            TVItem(
                id: "e11\(index + 1)", kind: .episode, title: part.title, year: part.year,
                overview: part.overview, showID: "s1", showTitle: title, season: 1, episode: index + 1,
                durationMs: part.seconds * 1000, backdropURL: picture("caminandes-s1e\(index + 1)"),
                watched: index == 0, playedAtMs: index == 0 ? 1000 : nil
            )
        }
    }

    var home: HomeContent {
        var next = episodes[1]
        next.upNext = true
        let started = movies.filter { $0.progress != nil }
        return HomeContent(
            continueWatching: Array(started.prefix(1)) + [next] + Array(started.dropFirst()),
            recentMovies: Array(movies.dropFirst()) + Array(movies.prefix(1)),
            recentShows: [show]
        )
    }

    func genres(id: String) -> [String] {
        guard let n = Int(id.dropFirst()), id.hasPrefix("m"), Self.films.indices.contains(n - 1) else {
            return ["Animation", "Comedy"]
        }
        return Self.films[n - 1].genres
    }

    private struct Film: Sendable {
        let slug: String
        let title: String
        let year: Int
        let seconds: Int64
        let genres: [String]
        var progress: Double?
        let overview: String
    }

    private struct Part: Sendable {
        let title: String
        let year: Int
        let seconds: Int64
        let overview: String
    }

    private static let films: [Film] = [
        Film(slug: "sintel", title: "Sintel", year: 2010, seconds: 888, genres: ["Animation", "Fantasy"], progress: 0.46,
             overview: "A young woman crosses a frozen, dangerous land in search of the baby dragon she once rescued and raised."),
        Film(slug: "spring", title: "Spring", year: 2019, seconds: 464, genres: ["Animation", "Fantasy"],
             overview: "A shepherd girl and her dog face ancient spirits to keep the cycle of life turning."),
        Film(slug: "cosmos-laundromat", title: "Cosmos Laundromat", year: 2015, seconds: 730, genres: ["Animation", "Comedy"],
             overview: "On a desolate island, a sheep who has had enough of life meets a strange salesman "
                 + "who offers him a trip through other worlds."),
        Film(slug: "tears-of-steel", title: "Tears of Steel", year: 2012, seconds: 734, genres: ["Science Fiction"], progress: 0.27,
             overview: "In a ruined future Amsterdam, scientists and soldiers try to stop an army of robots "
                 + "by reliving a breakup from long ago."),
        Film(slug: "big-buck-bunny", title: "Big Buck Bunny", year: 2008, seconds: 596, genres: ["Animation", "Comedy"],
             overview: "A big, gentle rabbit takes playful revenge on three rodents who bully the small creatures of his forest."),
        Film(slug: "coffee-run", title: "Coffee Run", year: 2020, seconds: 184, genres: ["Animation"],
             overview: "Fuelled by caffeine, a young woman runs through the bittersweet memories of her life."),
    ]

    private static let parts: [Part] = [
        Part(title: "Llama Drama", year: 2013, seconds: 90,
             overview: "Koro wants to cross a road. It turns out harder than it looks."),
        Part(title: "Gran Dillama", year: 2013, seconds: 146,
             overview: "The grass is always greener on the other side of the electric fence."),
        Part(title: "Llamigos", year: 2016, seconds: 150,
             overview: "Koro meets Oti the penguin, and a battle over one red berry begins."),
    ]
}

/// Pictures of the demo films from the disk; the app itself only takes
/// http(s) ones.
struct DemoImageSource: ImageSource {
    func fetchImage(_ remoteURL: String) async throws -> Data {
        guard let url = URL(string: remoteURL), url.isFileURL else { throw ImageSourceError.badURL(remoteURL) }
        return try Data(contentsOf: url)
    }
}
