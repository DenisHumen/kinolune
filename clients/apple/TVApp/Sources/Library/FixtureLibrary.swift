// SPDX-License-Identifier: MPL-2.0
// TV-007: a small made-up library for UI tests and previews (launch
// argument `-fixture-library`). Neutral titles only, no images.
import Foundation

struct FixtureLibrary: LibraryBrowsing {
    /// Launch argument that makes the app use this library.
    static let launchArgument = "-fixture-library"
    /// Launch argument for an empty library (the empty Home).
    static let emptyLaunchArgument = "-fixture-library-empty"

    var empty = false

    static let movieList: [TVItem] = (1 ... 14).map { n in
        TVItem(
            id: "m\(n)", kind: .movie, title: "Sample Movie \(n)", year: 2000 + n,
            overview: "Overview of sample movie \(n). A short line that stands in for the plot.",
            durationMs: Int64(90 + n) * 60000
        )
    }

    static let showList: [TVItem] = (1 ... 4).map { n in
        TVItem(
            id: "s\(n)", kind: .show, title: "Sample Show \(n)", year: 2010 + n,
            overview: "Overview of sample show \(n)."
        )
    }

    /// Show 1: two seasons of four episodes and one special.
    static func episodeList(showID: String) -> [TVItem] {
        guard let show = showList.first(where: { $0.id == showID }) else { return [] }
        let number = Int(showID.dropFirst()) ?? 0
        var out: [TVItem] = []
        let seasons: [(Int, Int)] = [(1, 4), (2, 4), (0, 1)]
        for (season, count) in seasons {
            for e in 1 ... count {
                out.append(TVItem(
                    id: "e\(number * 100 + season * 10 + e)", kind: .episode,
                    title: "Episode \(e)", year: show.year,
                    overview: "Season \(season), episode \(e) of \(show.title).",
                    showID: showID, showTitle: show.title, season: season, episode: e, durationMs: 45 * 60000
                ))
            }
        }
        return out
    }

    func home(rowLimit: Int) throws -> HomeContent {
        guard !empty else { return HomeContent() }
        var started = Self.movieList[2]
        started.progress = 0.4
        var next = Self.episodeList(showID: "s1")[1]
        next.upNext = true
        return HomeContent(
            continueWatching: [started, next],
            recentMovies: Array(Self.movieList.reversed().prefix(rowLimit)),
            recentShows: Array(Self.showList.prefix(rowLimit))
        )
    }

    func movies() throws -> [TVItem] { empty ? [] : Self.movieList }
    func shows() throws -> [TVItem] { empty ? [] : Self.showList }
    func episodes(showID: String) throws -> [TVItem] { empty ? [] : Self.episodeList(showID: showID) }

    func item(id: String) throws -> TVItem? {
        guard !empty else { return nil }
        if let found = (Self.movieList + Self.showList).first(where: { $0.id == id }) { return found }
        return Self.showList.lazy.flatMap { Self.episodeList(showID: $0.id) }.first { $0.id == id }
    }

    func genres(id: String) throws -> [String] {
        id.hasPrefix("s") ? ["Drama", "Mystery"] : ["Adventure"]
    }
}
