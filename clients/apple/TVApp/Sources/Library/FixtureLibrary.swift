// SPDX-License-Identifier: MPL-2.0
// TV-007: a small made-up library for UI tests and previews (launch
// argument `-fixture-library`). Neutral titles only, no images; with
// `-demo-films` the open films of ``DemoFilms`` (DOC-014).
// TV-011: with `-fixture-profiles` it has the profiles of
// ``FixtureProfiles``; the kid profile sees only the first movies and shows
// (as if the others were rated above its limit).
import Foundation

struct FixtureLibrary: LibraryBrowsing {
    /// Launch argument that makes the app use this library.
    static let launchArgument = "-fixture-library"
    /// Launch argument for an empty library (the empty Home).
    static let emptyLaunchArgument = "-fixture-library-empty"
    /// BUG-100: movie 3 leaves the library while Home is open: its card is
    /// there until its page is asked for.
    static let vanishingLaunchArgument = "-fixture-movie-vanishes"

    /// BUG-734: movie 3 is left in the middle on its page and in the player
    /// too, not only on Home.
    static let startedLaunchArgument = "-fixture-started"
    static let startedProgress = 0.4

    /// Whether movie 3 is gone; one for the launch, read off the main actor.
    private final class Vanished: @unchecked Sendable {
        private let lock = NSLock()
        private var gone = false
        private let on = ProcessInfo.processInfo.arguments.contains(vanishingLaunchArgument)

        func asked(_ id: String) {
            guard on, id == "m3" else { return }
            lock.withLock { gone = true }
        }

        func contains(_ id: String) -> Bool { id == "m3" && lock.withLock { gone } }
    }

    private static let vanished = Vanished()

    /// LIB-030: launch argument for a library that was repaired on open
    /// (the notice of UI tests and screenshots).
    static let repairArgument = "-fixtureRepair"

    /// A repair told once, like the core's.
    final class RepairOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var repair: LibraryRepairNotice?

        init(_ repair: LibraryRepairNotice?) { self.repair = repair }

        func take() -> LibraryRepairNotice? {
            lock.withLock {
                defer { repair = nil }
                return repair
            }
        }
    }

    /// Rolled back to a copy of two hours ago.
    static let sampleRepair = LibraryRepairNotice(restoredFrom: Date(timeIntervalSinceNow: -2 * 3600), userDataLost: false)
    static let launchRepair = RepairOnce(
        ProcessInfo.processInfo.arguments.contains(repairArgument) ? sampleRepair : nil
    )

    var empty = false
    var repairs: RepairOnce = FixtureLibrary.launchRepair

    func takeRepair() -> LibraryRepairNotice? { repairs.take() }

    func checkpoint() {}
    /// Profiles of this library (TV-011).
    var profiles: FixtureProfiles = .single()
    /// Movie 3 is started everywhere (``startedLaunchArgument``).
    var started = ProcessInfo.processInfo.arguments.contains(FixtureLibrary.startedLaunchArgument)

    /// What the kid profile sees: the first movies and shows.
    static let kidMovieCount = 6
    static let kidShowCount = 2

    var profileService: ProfileService? { profiles }
    /// TV-024: what was done with the titles.
    var changes = FixtureChanges()
    var actions: LibraryActing? { changes }

    private var kid: Bool { profiles.kidIsActive }

    private func visible(_ item: TVItem) -> Bool {
        guard !Self.vanished.contains(item.id), !changes.isDeleted(item) else { return false }
        guard kid else { return true }
        let id = item.kind == .episode ? (item.showID ?? item.id) : item.id
        let number = Int(id.dropFirst()) ?? Int.max
        return id.hasPrefix("m") ? number <= Self.kidMovieCount : number <= Self.kidShowCount
    }

    /// TV-019: an overview of more than three lines (movie 3, show 1).
    static let longOverview = overview(sentences: 9)
    /// One that is taller than the panel of the full text too (show 4).
    static let tallOverview = overview(sentences: 30)

    private static func overview(sentences: Int) -> String {
        (1 ... sentences).map {
            "Sentence \($0) of a long overview stands in for a plot that tells more than the page has room for."
        }.joined(separator: " ")
    }

    /// TV-020: watched movies, the watched show and the watched episodes of
    /// show 1 (the first one; the second is Up Next on Home).
    static let watchedMovies: Set<Int> = [2, 7, 13]
    static let watchedShow = 3

    // BUG-162: one typed step at a time; as single expressions these lists were
    // at the limit of what Xcode 16.4 type-checks "in reasonable time".
    static let movieList: [TVItem] = DemoFilms.current?.movies ?? (1 ... 14).map { movie($0) }

    private static func movie(_ n: Int) -> TVItem {
        let short = "Overview of sample movie \(n). A short line that stands in for the plot."
        let minutes = Int64(90 + n)
        return TVItem(
            id: "m\(n)", kind: .movie, title: "Sample Movie \(n)", year: 2000 + n,
            overview: n == 3 ? longOverview : short,
            durationMs: minutes * 60000, watched: watchedMovies.contains(n)
        )
    }

    static let showList: [TVItem] = (DemoFilms.current?.show).map { [$0] } ?? (1 ... 4).map { show($0) }

    private static func show(_ n: Int) -> TVItem {
        var title = "Sample Show \(n)"
        var originalTitle: String?
        var text = "Overview of sample show \(n)."
        if n == 1 { text = longOverview }
        if n == 4 {
            title = "Sample Show 4 with a Title So Long That It Never Fits on One Line of the Page"
            originalTitle = "The Original Title of Sample Show 4"
            text = tallOverview
        }
        return TVItem(
            id: "s\(n)", kind: .show, title: title, originalTitle: originalTitle,
            year: 2010 + n, overview: text, watched: n == watchedShow
        )
    }

    /// Show 1: two seasons of four episodes and one special.
    static func episodeList(showID: String) -> [TVItem] {
        guard let show = showList.first(where: { $0.id == showID }) else { return [] }
        if let demo = DemoFilms.current { return demo.episodes }
        let number = Int(showID.dropFirst()) ?? 0
        var out: [TVItem] = []
        let seasons: [(Int, Int)] = [(1, 4), (2, 4), (0, 1)]
        for (season, count) in seasons {
            for e in 1 ... count {
                out.append(TVItem(
                    id: "e\(number * 100 + season * 10 + e)", kind: .episode,
                    title: "Episode \(e)", year: show.year,
                    overview: "Season \(season), episode \(e) of \(show.title).",
                    showID: showID, showTitle: show.title, season: season, episode: e, durationMs: 45 * 60000,
                    watched: show.watched || (number == 1 && season == 1 && e == 1),
                    playedAtMs: number == 1 && season == 1 && e == 1 ? 1000 : nil
                ))
            }
        }
        return out
    }

    func home(rowLimit: Int) throws -> HomeContent {
        guard !empty else { return HomeContent() }
        if let demo = DemoFilms.current { return changed(demo.home) }
        var started = Self.movieList[2]
        started.progress = Self.startedProgress
        var next = Self.episodeList(showID: "s1")[1]
        next.upNext = true
        return changed(HomeContent(
            continueWatching: [started, next].filter(visible),
            recentMovies: Array(Self.movieList.reversed().filter(visible).prefix(rowLimit)),
            recentShows: Array(Self.showList.filter(visible).prefix(rowLimit))
        ))
    }

    private func changed(_ home: HomeContent) -> HomeContent {
        let all = Self.movieList + Self.showList
        return HomeContent(
            continueWatching: home.continueWatching.filter { visible($0) && !changes.isHidden($0) }
                .map(changes.marked).filter { !$0.watched },
            recentMovies: home.recentMovies.filter(visible).map(changes.marked),
            recentShows: home.recentShows.filter(visible).map(changes.marked),
            favorites: changes.favoriteIDs.compactMap { id in all.first { $0.id == id } }
                .filter(visible).map(changes.marked)
        )
    }

    func movies(watchedLast: Bool) throws -> [TVItem] { sorted(Self.movieList, watchedLast) }
    func shows(watchedLast: Bool) throws -> [TVItem] { sorted(Self.showList, watchedLast) }

    private func sorted(_ items: [TVItem], _ watchedLast: Bool) -> [TVItem] {
        guard !empty else { return [] }
        let seen = items.filter(visible).map(changes.marked)
        return watchedLast ? seen.filter { !$0.watched } + seen.filter(\.watched) : seen
    }

    func search(_ text: String, limit: Int) throws -> SearchResults {
        guard !empty else { return SearchResults() }
        let find = { (items: [TVItem]) in
            Array(items.filter(self.visible)
                .filter { $0.title.localizedCaseInsensitiveContains(text) }.prefix(limit))
        }
        return SearchResults(
            movies: find(Self.movieList), shows: find(Self.showList),
            episodes: find(Self.episodeList(showID: "s1"))
        )
    }

    func familySettings() throws -> [String: String?] { [:] }
    func recordSetting(_: String, _: String?) throws -> Bool { false }
    func episodes(showID: String) throws -> [TVItem] {
        empty ? [] : Self.episodeList(showID: showID).filter(visible).map(changes.marked)
    }

    func item(id: String) throws -> TVItem? {
        guard !empty else { return nil }
        Self.vanished.asked(id)
        if var found = (Self.movieList + Self.showList).first(where: { $0.id == id }) {
            if started, id == "m3" { found.progress = Self.startedProgress }
            return visible(found) ? changes.marked(found) : nil
        }
        return Self.showList.lazy.flatMap { Self.episodeList(showID: $0.id) }.first { $0.id == id }.flatMap {
            visible($0) ? changes.marked($0) : nil
        }
    }

    func genres(id: String) throws -> [String] {
        if let demo = DemoFilms.current { return demo.genres(id: id) }
        return id.hasPrefix("s") ? ["Drama", "Mystery"] : ["Adventure"]
    }

    /// TV-019: movie 3 and shows 1 and 4 are rated, the others are not.
    func facts(id: String) throws -> ItemFacts {
        guard DemoFilms.current == nil else { return ItemFacts() }
        return switch id {
        case "m3":
            ItemFacts(ratings: [TVRating(provider: "tmdb", value: 7.84, votes: 1200)], age: "PG-13")
        case "s1", "s4":
            ItemFacts(
                ratings: [
                    TVRating(provider: "anilist", value: 8.1),
                    TVRating(provider: "shikimori", value: 8.45),
                    TVRating(provider: "tmdb", value: 7.6, votes: 340),
                ],
                age: "16+"
            )
        default: ItemFacts()
        }
    }
}
